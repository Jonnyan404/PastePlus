import Foundation

public enum ClipboardKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case text
    case link
    case image
    /// Files or folders copied in Finder. Only absolute paths are stored (`text`, one per line).
    case file

    public var id: String { rawValue }
}

public enum TodoPriority: String, Codable, CaseIterable, Identifiable, Sendable {
    case low
    case normal
    case high

    public var id: String { rawValue }
}

public enum TodoListFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case today
    case incomplete
    case completed

    public var id: String { rawValue }
}

public enum TodoDueState: Equatable, Sendable {
    case none
    case overdue
    case today
    case future
}

public enum ClipboardPayload: Equatable, Sendable {
    case text(String)
    case image(data: Data, fileExtension: String, pasteboardData: Data? = nil)
    case files([String])
}

public struct ClipboardRecord: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var kind: ClipboardKind
    public var preview: String
    public var text: String?
    public var urlString: String?
    public var imagePath: String?
    public var sourceApplicationName: String?
    public var sourceApplicationBundleIdentifier: String?
    public var contentHash: String
    public var createdAt: Date
    public var lastUsedAt: Date?
    /// 收藏时间独立于最近使用时间，空值表示未收藏。
    public var favoritedAt: Date?

    public var isFavorite: Bool { favoritedAt != nil }

    public init(
        id: UUID = UUID(),
        kind: ClipboardKind,
        preview: String,
        text: String? = nil,
        urlString: String? = nil,
        imagePath: String? = nil,
        sourceApplicationName: String? = nil,
        sourceApplicationBundleIdentifier: String? = nil,
        contentHash: String,
        createdAt: Date,
        lastUsedAt: Date? = nil,
        favoritedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.preview = preview
        self.text = text
        self.urlString = urlString
        self.imagePath = imagePath
        self.sourceApplicationName = sourceApplicationName
        self.sourceApplicationBundleIdentifier = sourceApplicationBundleIdentifier
        self.contentHash = contentHash
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.favoritedAt = favoritedAt
    }

    public static func fixture(
        id: UUID = UUID(),
        kind: ClipboardKind,
        preview: String,
        text: String? = nil,
        urlString: String? = nil,
        imagePath: String? = nil,
        sourceApplicationName: String? = nil,
        sourceApplicationBundleIdentifier: String? = nil,
        contentHash: String? = nil,
        createdAt: Date,
        lastUsedAt: Date? = nil,
        favoritedAt: Date? = nil
    ) -> ClipboardRecord {
        ClipboardRecord(
            id: id,
            kind: kind,
            preview: preview,
            text: text,
            urlString: urlString,
            imagePath: imagePath,
            sourceApplicationName: sourceApplicationName,
            sourceApplicationBundleIdentifier: sourceApplicationBundleIdentifier,
            contentHash: contentHash ?? "\(kind.rawValue):\(preview):\(text ?? ""):\(urlString ?? ""):\(imagePath ?? "")",
            createdAt: createdAt,
            lastUsedAt: lastUsedAt,
            favoritedAt: favoritedAt
        )
    }
}

public struct TodoItem: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var isCompleted: Bool
    public var categoryPath: String
    public var externalLinkString: String?
    public var priority: TodoPriority
    public var dueDate: Date?
    public var sourceRecordID: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        detail: String = "",
        isCompleted: Bool = false,
        categoryPath: String,
        externalLinkString: String? = nil,
        priority: TodoPriority = .normal,
        dueDate: Date? = nil,
        sourceRecordID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isCompleted = isCompleted
        self.categoryPath = categoryPath
        self.externalLinkString = externalLinkString
        self.priority = priority
        self.dueDate = dueDate
        self.sourceRecordID = sourceRecordID
        self.createdAt = createdAt
    }

    @discardableResult
    public mutating func rename(to title: String) -> Bool {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTitle.isEmpty else {
            return false
        }
        self.title = normalizedTitle
        return true
    }

    public func dueState(now: Date = Date(), calendar: Calendar = .current) -> TodoDueState {
        guard let dueDate else {
            return .none
        }
        if calendar.isDate(dueDate, inSameDayAs: now) {
            return .today
        }
        return dueDate < calendar.startOfDay(for: now) ? .overdue : .future
    }
}

public enum TodoListPresentation {
    public static func items(
        _ items: [TodoItem],
        filter: TodoListFilter,
        categoryPath: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [TodoItem] {
        items
            .filter { item in
                guard categoryPath == nil || item.categoryPath == categoryPath else {
                    return false
                }
                switch filter {
                case .all:
                    return true
                case .today:
                    return item.dueDate.map { calendar.isDate($0, inSameDayAs: now) } == true
                case .incomplete:
                    return !item.isCompleted
                case .completed:
                    return item.isCompleted
                }
            }
            .sorted { lhs, rhs in
                if lhs.isCompleted != rhs.isCompleted {
                    return !lhs.isCompleted
                }
                switch (lhs.dueDate, rhs.dueDate) {
                case let (left?, right?) where left != right:
                    return left < right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.createdAt > rhs.createdAt
                }
            }
    }
}

public struct QRCodeRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var content: String
    public var imagePath: String
    public var sourceRecordID: UUID?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        content: String,
        imagePath: String,
        sourceRecordID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.content = content
        self.imagePath = imagePath
        self.sourceRecordID = sourceRecordID
        self.createdAt = createdAt
    }
}

public enum AppAppearance: String, Codable, Equatable, Sendable, CaseIterable {
    case dark
    case light
}

/// Stable theme identifiers persisted in user settings. Visual tokens live in the app target,
/// so adding a skin does not couple the core domain to SwiftUI or AppKit.
public enum AppTheme: String, Codable, Equatable, Sendable, CaseIterable {
    case ink
    case paper
    case sakura
    case blueprint
    case glass
    case pixel
    case brutalism

    public var appearance: AppAppearance {
        switch self {
        case .ink, .blueprint, .pixel, .brutalism: .dark
        case .paper, .sakura, .glass: .light
        }
    }

    public init(legacyAppearance: AppAppearance) {
        switch legacyAppearance {
        case .dark: self = .ink
        case .light: self = .paper
        }
    }
}

public struct AppSettings: Equatable, Sendable {
    public var historyLimits: ClipboardHistoryLimits
    public var isMonitoringPaused: Bool
    public var autoHidePanels: Bool
    /// Compatibility accessors retained for existing UI integrations.
    public var retentionDays: Int {
        get { historyLimits.retentionDays }
        set { historyLimits.retentionDays = newValue }
    }

    public var maxImageBytes: Int {
        get { Int(min(historyLimits.maximumImageBytes, Int64(Int.max))) }
        set { historyLimits.maximumImageBytes = Int64(max(0, newValue)) }
    }
    public var historyHotKey: HotKey
    /// 全局快速操作的唯一运行配置。
    public var quickActions: [QuickActionBinding]
    /// 历史面板内切换当前记录的收藏状态。
    public var favoriteHotKey: HotKey
    public var todoHotKey: HotKey
    public var collageHotKey: HotKey
    public var screenshotHotKey: HotKey
    /// Global: start region screenshot and open OCR immediately after choosing a region.
    public var ocrScreenshotHotKey: HotKey
    /// Contextual: pin selection (screenshot annotate / history panel). Not a global Carbon hotkey.
    public var pinHotKey: HotKey
    /// Contextual: copy screenshot during annotate. Not a global Carbon hotkey (would steal system copy).
    public var copyHotKey: HotKey
    /// Contextual: save screenshot during annotate (default `⌘S`). Not a global Carbon hotkey.
    public var screenshotSaveHotKey: HotKey
    /// Contextual: start scrolling long capture during annotate (default `S`). Not a global Carbon hotkey.
    public var screenshotLongCaptureHotKey: HotKey
    /// Contextual: toggle OCR panel during annotate (default `O`). Not a global Carbon hotkey.
    public var screenshotOCRHotKey: HotKey
    /// Contextual: open region recording popover during annotate (default `R`). Not a global Carbon hotkey.
    public var screenshotRecordHotKey: HotKey
    /// Contextual: toggle color picker during annotate (default `C`). Not a global Carbon hotkey.
    public var screenshotColorPickerHotKey: HotKey
    /// Contextual: restore older remembered crop while selecting (default `,`).
    public var previousScreenshotRegionHotKey: HotKey
    /// Contextual: restore newer remembered crop while selecting (default `.`).
    public var nextScreenshotRegionHotKey: HotKey
    /// Last 5 screenshot regions, with optional frozen-screen snapshots (newest first).
    public var recentScreenshotRegions: ScreenshotRegionMemory
    /// Persist the frozen full-screen image and committed annotations for recent screenshot regions.
    public var rememberScreenshotScreen: Bool
    /// Last eyedropper display format (`#hex` / `rgb(...)` / components).
    public var pickedColorFormat: PickedColorFormat
    /// Favorite collage template IDs; order is display priority (most recent star first).
    public var favoriteCollageTemplateIDs: [String]
    /// Last used collage style (spacing, corners, border, background, …).
    public var collageStyle: CollageStyle
    /// Last used export resolution scale.
    public var collageExportScale: CollageExportScale
    /// Last selected collage template id.
    public var lastCollageTemplateID: String
    /// Corner radius / shadow applied when copying or exporting screenshots.
    public var screenshotStyle: ScreenshotStyle
    /// Default directory for exported images and downloads (empty = system Downloads).
    public var exportDirectoryPath: String
    /// Default directory for exported Markdown collection folders (empty = system Downloads).
    public var markdownExportDirectoryPath: String
    /// Region recording defaults (duration, fps, overlays).
    public var screenRecordSettings: ScreenRecordSettings
    public var theme: AppTheme
    /// 界面语言（默认跟随系统，可手动切换中英文）。
    public var language: AppLanguage
    /// 历史面板的呈现形态（标准卡片栏 / 晾衣架）。
    public var historyPanelStyle: HistoryPanelStyle
    /// 历史面板贴靠的屏幕边缘（底部 / 顶部）。
    public var historyPanelPlacement: HistoryPanelPlacement
    /// 待办面板贴靠的屏幕边缘（右侧 / 左侧）。
    public var todoPanelPlacement: TodoPanelPlacement
    /// 半透明主题的表面不透明度，每个主题各存一份，见 `ThemeSurfaceOpacity`。
    /// 没有记录的主题用主题自带的透明度。
    public var themeSurfaceSolidity: [AppTheme: Double] = [:]
    /// 历史面板自定义背景图配置（晾衣架取景窗 / 标准卡片栏底图）。
    public var panelBackdrop: PanelBackdropSettings = .default
    /// 操作音效反馈配置（默认关闭）。
    public var soundFeedback: SoundFeedbackSettings = .default
    /// 历史面板自定义标签页顺序与显隐配置。
    public var historyTabs: HistoryTabSettings = .default
    /// 待办快捷键是否在历史面板内直接打开待办标签页（仅当待办标签页可见时生效）。
    public var openTodoInHistoryPanel: Bool = false
    /// 上一次打开历史面板时所在的标签页。
    public var lastHistoryTab: HistoryFilter? = nil

    /// 当前主题的表面不透明度（0 = 主题原样，1 = 完全不透明）。
    public var surfaceSolidity: Double {
        get { ThemeSurfaceOpacity.clamped(themeSurfaceSolidity[theme] ?? 0) }
        set { themeSurfaceSolidity[theme] = ThemeSurfaceOpacity.clamped(newValue) }
    }

    /// Source-compatible bridge for integrations that still set a binary appearance.
    public var appearance: AppAppearance {
        get { theme.appearance }
        set { theme = AppTheme(legacyAppearance: newValue) }
    }

    public init(
        retentionDays: Int = 30,
        isMonitoringPaused: Bool = false,
        autoHidePanels: Bool = true,
        maxImageBytes: Int = 10 * 1024 * 1024,
        historyLimits: ClipboardHistoryLimits? = nil,
        historyHotKey: HotKey = .historyDefault,
        quickActions: [QuickActionBinding] = QuickActionBinding.defaults,
        favoriteHotKey: HotKey = .favoriteDefault,
        todoHotKey: HotKey = .todoDefault,
        collageHotKey: HotKey = .collageDefault,
        screenshotHotKey: HotKey = .screenshotDefault,
        ocrScreenshotHotKey: HotKey = .ocrScreenshotDefault,
        pinHotKey: HotKey = .pinDefault,
        copyHotKey: HotKey = .copyDefault,
        screenshotSaveHotKey: HotKey = .screenshotSaveDefault,
        screenshotLongCaptureHotKey: HotKey = .screenshotLongCaptureDefault,
        screenshotOCRHotKey: HotKey = .screenshotOCRDefault,
        screenshotRecordHotKey: HotKey = .screenshotRecordDefault,
        screenshotColorPickerHotKey: HotKey = .screenshotColorPickerDefault,
        previousScreenshotRegionHotKey: HotKey = .previousScreenshotRegionDefault,
        nextScreenshotRegionHotKey: HotKey = .nextScreenshotRegionDefault,
        recentScreenshotRegions: ScreenshotRegionMemory = .empty,
        rememberScreenshotScreen: Bool = false,
        pickedColorFormat: PickedColorFormat = .hex,
        favoriteCollageTemplateIDs: [String] = [],
        collageStyle: CollageStyle = .default,
        collageExportScale: CollageExportScale = .x2,
        lastCollageTemplateID: String = CollageTemplateCatalog.default.id,
        screenshotStyle: ScreenshotStyle = .default,
        exportDirectoryPath: String = "",
        markdownExportDirectoryPath: String = "",
        screenRecordSettings: ScreenRecordSettings = .default,
        theme: AppTheme = .ink,
        language: AppLanguage = .system,
        historyPanelStyle: HistoryPanelStyle = .cards,
        historyPanelPlacement: HistoryPanelPlacement = .bottom,
        todoPanelPlacement: TodoPanelPlacement = .right,
        panelBackdrop: PanelBackdropSettings = .default,
        soundFeedback: SoundFeedbackSettings = .default,
        historyTabs: HistoryTabSettings = .default,
        openTodoInHistoryPanel: Bool = false,
        lastHistoryTab: HistoryFilter? = nil,
        appearance: AppAppearance? = nil
    ) {
        self.historyLimits = historyLimits ?? ClipboardHistoryLimits(
            retentionDays: min(max(retentionDays, 0), ClipboardHistoryLimits.maximumRetentionDays),
            maximumImageBytes: Int64(maxImageBytes)
        )
        self.isMonitoringPaused = isMonitoringPaused
        self.autoHidePanels = autoHidePanels
        self.historyHotKey = historyHotKey
        self.quickActions = quickActions
        self.favoriteHotKey = favoriteHotKey
        self.todoHotKey = todoHotKey
        self.collageHotKey = collageHotKey
        self.screenshotHotKey = screenshotHotKey
        self.ocrScreenshotHotKey = ocrScreenshotHotKey
        self.pinHotKey = pinHotKey
        self.copyHotKey = copyHotKey
        self.screenshotSaveHotKey = screenshotSaveHotKey
        self.screenshotLongCaptureHotKey = screenshotLongCaptureHotKey
        self.screenshotOCRHotKey = screenshotOCRHotKey
        self.screenshotRecordHotKey = screenshotRecordHotKey
        self.screenshotColorPickerHotKey = screenshotColorPickerHotKey
        self.previousScreenshotRegionHotKey = previousScreenshotRegionHotKey
        self.nextScreenshotRegionHotKey = nextScreenshotRegionHotKey
        self.recentScreenshotRegions = recentScreenshotRegions
        self.rememberScreenshotScreen = rememberScreenshotScreen
        self.pickedColorFormat = pickedColorFormat
        self.favoriteCollageTemplateIDs = favoriteCollageTemplateIDs
        self.collageStyle = collageStyle
        self.collageExportScale = collageExportScale
        self.lastCollageTemplateID = lastCollageTemplateID
        self.screenshotStyle = screenshotStyle
        self.exportDirectoryPath = exportDirectoryPath
        self.markdownExportDirectoryPath = markdownExportDirectoryPath
        self.screenRecordSettings = screenRecordSettings
        self.theme = appearance.map { AppTheme(legacyAppearance: $0) } ?? theme
        self.language = language
        self.historyPanelStyle = historyPanelStyle
        self.historyPanelPlacement = historyPanelPlacement
        self.todoPanelPlacement = todoPanelPlacement
        self.panelBackdrop = panelBackdrop.clamped()
        self.soundFeedback = soundFeedback.clamped()
        self.historyTabs = historyTabs
        self.openTodoInHistoryPanel = openTodoInHistoryPanel
        self.lastHistoryTab = lastHistoryTab
        normalizeHistoryTabs()
    }

    public mutating func normalizeHistoryTabs() {
        historyTabs = historyTabs.normalized()
        if !historyTabs.containsTodos {
            openTodoInHistoryPanel = false
        }
    }
}

public struct AppSettingsChange: Equatable, Sendable {
    public var hotKeysChanged: Bool
    public var autoHideChanged: Bool
    public var themeChanged: Bool
    /// 历史面板形态变化时需要重建面板内容。
    public var historyPanelStyleChanged: Bool
    /// 历史或待办面板的贴靠边缘变化时需要重新定位面板。
    public var panelPlacementChanged = false
    /// 界面语言变化时需要刷新菜单、窗口标题与全部面板。
    public var languageChanged = false
    /// 历史面板自定义背景图配置变化时需要同步背景缓存。
    public var panelBackdropChanged = false
    /// 操作音效配置变化时需要同步到 SoundFeedbackManager。
    public var soundFeedbackChanged = false
    /// 历史面板标签页顺序、显隐或待办快捷键路由配置变化。
    public var historyTabsChanged = false
    public var appearanceChanged: Bool {
        get { themeChanged }
        set { themeChanged = newValue }
    }

    public init(
        hotKeysChanged: Bool,
        autoHideChanged: Bool,
        appearanceChanged: Bool = false,
        historyPanelStyleChanged: Bool = false
    ) {
        self.hotKeysChanged = hotKeysChanged
        self.autoHideChanged = autoHideChanged
        themeChanged = appearanceChanged
        self.historyPanelStyleChanged = historyPanelStyleChanged
    }

    public init(
        hotKeysChanged: Bool,
        autoHideChanged: Bool,
        themeChanged: Bool,
        historyPanelStyleChanged: Bool = false
    ) {
        self.hotKeysChanged = hotKeysChanged
        self.autoHideChanged = autoHideChanged
        self.themeChanged = themeChanged
        self.historyPanelStyleChanged = historyPanelStyleChanged
    }

    public init(previous: AppSettings, next: AppSettings) {
        hotKeysChanged =
            previous.historyHotKey != next.historyHotKey
            || previous.quickActions != next.quickActions
            || previous.favoriteHotKey != next.favoriteHotKey
            || previous.todoHotKey != next.todoHotKey
            || previous.collageHotKey != next.collageHotKey
            || previous.screenshotHotKey != next.screenshotHotKey
            || previous.ocrScreenshotHotKey != next.ocrScreenshotHotKey
            || previous.pinHotKey != next.pinHotKey
            || previous.copyHotKey != next.copyHotKey
            || previous.screenshotSaveHotKey != next.screenshotSaveHotKey
            || previous.screenshotLongCaptureHotKey != next.screenshotLongCaptureHotKey
            || previous.screenshotOCRHotKey != next.screenshotOCRHotKey
            || previous.screenshotRecordHotKey != next.screenshotRecordHotKey
            || previous.screenshotColorPickerHotKey != next.screenshotColorPickerHotKey
            || previous.previousScreenshotRegionHotKey != next.previousScreenshotRegionHotKey
            || previous.nextScreenshotRegionHotKey != next.nextScreenshotRegionHotKey
        autoHideChanged = previous.autoHidePanels != next.autoHidePanels
        themeChanged = previous.theme != next.theme
            || previous.surfaceSolidity != next.surfaceSolidity
        historyPanelStyleChanged = previous.historyPanelStyle != next.historyPanelStyle
        panelPlacementChanged =
            previous.historyPanelPlacement != next.historyPanelPlacement
            || previous.todoPanelPlacement != next.todoPanelPlacement
        languageChanged = previous.language != next.language
        panelBackdropChanged = previous.panelBackdrop != next.panelBackdrop
        soundFeedbackChanged = previous.soundFeedback != next.soundFeedback
        historyTabsChanged =
            previous.historyTabs != next.historyTabs
            || previous.openTodoInHistoryPanel != next.openTodoInHistoryPanel
    }
}

public enum LaunchAtLoginStatus: Equatable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound

    public var isSwitchOn: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .notRegistered, .notFound:
            return false
        }
    }

    public var canToggle: Bool {
        true
    }
}

public enum PanelEdge: String, Codable, Equatable, Sendable {
    case bottom
    case top
    case right
    case left
}

/// 历史面板贴靠的屏幕边缘。历史面板是横向长条，只允许贴在上下边缘。
public enum HistoryPanelPlacement: String, Codable, Equatable, Sendable, CaseIterable {
    case bottom
    case top

    public var edge: PanelEdge {
        switch self {
        case .bottom: .bottom
        case .top: .top
        }
    }
}

/// 待办面板贴靠的屏幕边缘。待办面板是纵向长条，只允许贴在左右边缘。
public enum TodoPanelPlacement: String, Codable, Equatable, Sendable, CaseIterable {
    case right
    case left

    public var edge: PanelEdge {
        switch self {
        case .right: .right
        case .left: .left
        }
    }
}

public struct PanelPresentation: Codable, Equatable, Sendable {
    public var edge: PanelEdge
    public var visibleFraction: Double
    public var minimumLength: Double
    public var maximumLength: Double

    public init(edge: PanelEdge, visibleFraction: Double, minimumLength: Double, maximumLength: Double) {
        self.edge = edge
        self.visibleFraction = visibleFraction
        self.minimumLength = minimumLength
        self.maximumLength = maximumLength
    }

    public static let historyDefault = PanelPresentation(
        edge: .bottom,
        visibleFraction: 0.26,
        minimumLength: HistoryPanelLayout.requiredHeight,
        maximumLength: HistoryPanelLayout.requiredHeight
    )
    /// 晾衣架形态：悬浮工具条 + 横杆 + 一排小卡片。
    ///
    /// 最小高度必须容纳 `ClotheslineLayout.requiredHeight`（工具条预算 + 横杆 + 挂点 + 卡片 + 阴影余量），
    /// 上限只比它略高，避免面板过高时卡片悬在半空。
    public static let historyClothesline = PanelPresentation(edge: .bottom, visibleFraction: 0.30, minimumLength: 280, maximumLength: 340)
    public static let todoDefault = PanelPresentation(edge: .right, visibleFraction: 0.34, minimumLength: 380, maximumLength: 560)

    /// 尺寸不变，只换贴靠边缘。
    public func placed(at edge: PanelEdge) -> PanelPresentation {
        var copy = self
        copy.edge = edge
        return copy
    }

    /// 面板在屏幕可见区域内的目标位置：沿贴靠边缘铺满，另一个方向按比例取长度并限制在上下限之间。
    public func frame(in screenFrame: PanelScreenFrame) -> PanelScreenFrame {
        switch edge {
        case .bottom, .top:
            let height = max(minimumLength, min(maximumLength, screenFrame.height * visibleFraction))
            let y = edge == .bottom ? screenFrame.y : screenFrame.maxY - height
            return PanelScreenFrame(x: screenFrame.x, y: y, width: screenFrame.width, height: height)
        case .right, .left:
            let width = max(minimumLength, min(maximumLength, screenFrame.width * visibleFraction))
            let x = edge == .right ? screenFrame.maxX - width : screenFrame.x
            return PanelScreenFrame(x: x, y: screenFrame.y, width: width, height: screenFrame.height)
        }
    }
}

public struct PanelShowPolicy: Equatable, Sendable {
    public var minimumInterval: TimeInterval
    private var lastShowAt: Date?

    public init(minimumInterval: TimeInterval = 0.3) {
        self.minimumInterval = minimumInterval
    }

    public mutating func shouldShow(now: Date = Date(), isVisible: Bool) -> Bool {
        defer { lastShowAt = now }
        guard isVisible, let lastShowAt else {
            return true
        }
        return now.timeIntervalSince(lastShowAt) >= minimumInterval
    }
}

public enum PanelPinPolicy {
    public static func effectiveAutoHide(requestedAutoHide: Bool, isPinned: Bool) -> Bool {
        requestedAutoHide && !isPinned
    }

    public static func allowsAutomaticHide(
        autoHideEnabled: Bool,
        isPinned: Bool,
        isAnimatingHide: Bool,
        isSuspended: Bool
    ) -> Bool {
        autoHideEnabled && !isPinned && !isAnimatingHide && !isSuspended
    }

    /// Translucent chrome can deliver a click to the window behind while the
    /// cursor is still inside the panel. That resigns key; it must not hide.
    public static func shouldHideOnResignKey(
        autoHideEnabled: Bool,
        isPinned: Bool,
        isAnimatingHide: Bool,
        isSuspended: Bool,
        mouseLocation: PanelPoint,
        panelFrame: PanelScreenFrame
    ) -> Bool {
        guard allowsAutomaticHide(
            autoHideEnabled: autoHideEnabled,
            isPinned: isPinned,
            isAnimatingHide: isAnimatingHide,
            isSuspended: isSuspended
        ) else {
            return false
        }
        return !panelFrame.contains(mouseLocation)
    }
}

public enum PanelShortcutToggleAction: Equatable, Sendable {
    case show
    case hide
}

public enum PanelShortcutTogglePolicy {
    public static func action(isVisible: Bool) -> PanelShortcutToggleAction {
        isVisible ? .hide : .show
    }
}

public struct PanelPoint: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PanelScreenFrame: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func contains(_ point: PanelPoint) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func offsetBy(dx: Double, dy: Double) -> PanelScreenFrame {
        PanelScreenFrame(x: x + dx, y: y + dy, width: width, height: height)
    }

    public func intersects(_ other: PanelScreenFrame) -> Bool {
        x < other.maxX && maxX > other.x && y < other.maxY && maxY > other.y
    }

    public func intersectionArea(with other: PanelScreenFrame) -> Double {
        let overlapWidth = max(0, min(maxX, other.maxX) - max(x, other.x))
        let overlapHeight = max(0, min(maxY, other.maxY) - max(y, other.y))
        return overlapWidth * overlapHeight
    }
}

public enum DrawerScreenSelection {
    public static func visibleFrame(
        preferredWindowFrame: PanelScreenFrame? = nil,
        mouseLocation: PanelPoint,
        screenFrames: [PanelScreenFrame],
        currentPanelFrame: PanelScreenFrame?,
        fallbackFrame: PanelScreenFrame?
    ) -> PanelScreenFrame? {
        if let preferredWindowFrame,
           let workingScreen = bestMatchingScreen(for: preferredWindowFrame, in: screenFrames) {
            return workingScreen
        }
        if let mouseScreen = screenFrames.first(where: { $0.contains(mouseLocation) }) {
            return mouseScreen
        }
        if let currentPanelFrame,
           let currentScreen = bestMatchingScreen(for: currentPanelFrame, in: screenFrames) {
            return currentScreen
        }
        return fallbackFrame ?? screenFrames.first
    }

    private static func bestMatchingScreen(
        for frame: PanelScreenFrame,
        in screenFrames: [PanelScreenFrame]
    ) -> PanelScreenFrame? {
        screenFrames
            .map { ($0, $0.intersectionArea(with: frame)) }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }?
            .0
    }
}

public enum DrawerAnimationPolicy {
    public static func canUseOffscreenSlide(
        edge: PanelEdge,
        targetFrame: PanelScreenFrame,
        screenFrames: [PanelScreenFrame]
    ) -> Bool {
        let hiddenFrame = hiddenFrame(edge: edge, targetFrame: targetFrame)
        return !screenFrames.contains { $0.intersects(hiddenFrame) }
    }

    public static func hiddenFrame(edge: PanelEdge, targetFrame: PanelScreenFrame) -> PanelScreenFrame {
        switch edge {
        case .bottom:
            return targetFrame.offsetBy(dx: 0, dy: -targetFrame.height)
        case .top:
            return targetFrame.offsetBy(dx: 0, dy: targetFrame.height)
        case .right:
            return targetFrame.offsetBy(dx: targetFrame.width, dy: 0)
        case .left:
            return targetFrame.offsetBy(dx: -targetFrame.width, dy: 0)
        }
    }
}

public enum CardAnchor: String, Codable, Equatable, Sendable {
    case topLeading
}

public struct ClipboardCardPresentation: Codable, Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var kindBadgeAnchor: CardAnchor

    public init(width: Double, height: Double, kindBadgeAnchor: CardAnchor) {
        self.width = width
        self.height = height
        self.kindBadgeAnchor = kindBadgeAnchor
    }

    public static let `default` = ClipboardCardPresentation(width: 220, height: 112, kindBadgeAnchor: .topLeading)
}

public enum HistoryPanelLayout {
    public static let headerHeight: Double = 44
    public static let dividerHeight: Double = 1
    /// 标准卡片与晾衣架卡片同尺寸。
    public static let cardWidth: Double = ClotheslineLayout.cardWidth
    public static let cardHeight: Double = ClotheslineLayout.cardHeight
    /// 卡片行上下留白，容纳选中阴影。
    public static let railVerticalPadding: Double = 12
    /// 顶栏 + 分隔线 + 一行卡片，抽屉高度正好包住内容，不再随屏幕拉高卡片。
    public static var requiredHeight: Double {
        headerHeight + dividerHeight + cardHeight + railVerticalPadding * 2
    }
    public static let qrInputHeight: Double = 30
    public static let qrComposerShowsPreview = false

    public static func bodyHeight(totalHeight: Double) -> Double {
        max(0, totalHeight - headerHeight - dividerHeight)
    }
}

/// 半透明主题的表面不透明度。
///
/// 主题里半透明的表面（卡片、工具条、输入框底色）在晾衣架这类透明窗口里会直接透出桌面，
/// 桌面花的时候看不清。用户可以把它们往实色调：0 保持主题原样，1 完全不透明。
public enum ThemeSurfaceOpacity {
    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    /// 按不透明度把原本的透明度往 1 推：`alpha + (1 - alpha) * solidity`。
    public static func alpha(_ alpha: Double, solidity: Double) -> Double {
        let alpha = min(max(alpha, 0), 1)
        return alpha + (1 - alpha) * clamped(solidity)
    }
}

/// 历史面板的呈现形态。形态与主题正交：主题管颜色与控件语汇，形态管布局与交互。
/// 晾衣架形态只作用于历史面板，不影响待办、设置、拼图与菜单栏下拉。
public enum HistoryPanelStyle: String, Codable, Equatable, Sendable, CaseIterable {
    /// 现有标准卡片栏：底部抽屉 + 横向滚动卡片。
    case cards
    /// 晾衣架：透明背景 + 绳索悬挂相纸 + 拖出到其他 App 粘贴。
    case clothesline
    /// 跟随光标：在鼠标指针旁弹出菜单栏同款的紧凑面板。
    case cursor
}

/// 历史面板内容筛选。两种形态共用，因此放在 Core 而非视图层。
public enum HistoryFilter: String, Codable, Equatable, Sendable, CaseIterable, Identifiable {
    case all
    case favorites
    case text
    case link
    case image
    case todos
    case qrCodes

    public var id: Self { self }

    /// 对应数据库查询的类型；`.all` / `.favorites` 不额外限制类型。
    /// 待办、二维码不查复制记录，沿用 `.all`。
    public var queryKind: HistoryQuery.Kind {
        switch self {
        case .all, .favorites, .todos, .qrCodes: .all
        case .text: .text
        case .link: .link
        case .image: .image
        }
    }

    /// 收藏筛选走独立的排序与过滤规则。
    public var favoritesOnly: Bool { self == .favorites }
}

/// 拖放落点的判定规则。
///
/// 拖放时 PastePlus 仍是前台 App，不能用 frontmost 判断目标，
/// 必须用落点坐标定位。这部分纯逻辑放在 Core 以便写行为测试。
/// 晾衣架卡片的双击判定。
///
/// 不只依赖系统给的 `clickCount`：系统按「双击速度」设置判定，调到最快时间隔很短，
/// 习惯点得慢一些的用户在晾衣架上永远双击不出来，而经典卡片的 SwiftUI 手势却能识别。
/// 因此自己按「同一张卡片、双击间隔内、位置几乎不动」再判定一次，间隔不短于 macOS 默认值；
/// 系统报 2 时也照样成立。
public enum ClotheslineClickPolicy {
    /// 一次按下。时间用事件时间戳（秒），坐标用屏幕点。
    public struct Press: Equatable, Sendable {
        public var time: Double
        public var x: Double
        public var y: Double
        public var recordID: UUID

        public init(time: Double, x: Double, y: Double, recordID: UUID) {
            self.time = time
            self.x = x
            self.y = y
            self.recordID = recordID
        }
    }

    /// 两次按下之间允许的最大位移，与拖拽阈值一致：再远就是拖拽了。
    public static let maximumDistance: Double = ClotheslineDropPolicy.dragThreshold
    /// 双击间隔下限，取 macOS 默认的双击速度。系统设得更慢时按系统设置。
    public static let minimumInterval: Double = 0.5

    /// 实际使用的双击间隔：系统设置与下限取较长者。
    public static func effectiveInterval(systemInterval: Double) -> Double {
        max(systemInterval, minimumInterval)
    }

    public static func isDoubleClick(
        previous: Press?,
        current: Press,
        systemClickCount: Int,
        interval: Double
    ) -> Bool {
        if systemClickCount >= 2 {
            return true
        }
        guard let previous, previous.recordID == current.recordID else { return false }
        let elapsed = current.time - previous.time
        guard elapsed >= 0, elapsed <= effectiveInterval(systemInterval: interval) else { return false }
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        return (dx * dx + dy * dy).squareRoot() <= maximumDistance
    }
}

public enum ClotheslineDropPolicy {
    /// 落点与起点的距离小于此值时视为「原地松手」，即取消拖拽。
    public static let cancelDistance: Double = 6
    /// 拖拽超过此距离才认为是拖拽，避免与点击选中冲突。
    public static let dragThreshold: Double = 6

    /// 拖放结束后的落地方式。
    public enum Outcome: String, Equatable, Sendable {
        /// 目标 App 已原生接收载荷，不需要再粘贴。
        case acceptedNatively
        /// 目标不接收，需要合成 ⌘V 降级粘贴。
        case needsSynthesizedPaste
        /// 拖拽被取消，没有写入剪贴板也没有粘贴。
        case cancelled
    }

    /// 拖放结束的原因。
    public enum EndReason: String, Equatable, Sendable {
        /// 用户主动取消（按 Esc）。
        case cancelledByUser
        /// 目标 App 拒绝了这次 drop。
        case rejectedByTarget
    }

    /// 跟踪当前有效拖放会话的标识。
    ///
    /// 源视图可能因收藏夹气泡关闭或列表回收而提前离开窗口，但只要面板本身未隐藏、
    /// 未切换形态、也未开始新的拖放，原会话的结束回调仍必须被接收以复原界面；
    /// 反之，面板已复位或开启新会话后，旧会话迟到的回调必须被忽略。
    public struct SessionTracker: Equatable, Sendable {
        public private(set) var activeSessionID: UUID?

        public init() {}

        public var isActive: Bool {
            activeSessionID != nil
        }

        public mutating func begin(_ sessionID: UUID) {
            activeSessionID = sessionID
        }

        public func matches(_ sessionID: UUID) -> Bool {
            activeSessionID == sessionID
        }

        public mutating func reset() {
            activeSessionID = nil
        }
    }

    /// 根据系统给出的拖放结果、结束原因与落点位移，决定这次拖放该如何落地。
    ///
    /// - Parameters:
    ///   - operationAccepted: 系统给出的操作结果非空，表示目标已原生接收。
    ///   - dropDistance: 落点与拖拽起点的距离。
    ///   - reason: 拖放结束的原因。系统取消与目标拒收必须区分：
    ///     用户按 Esc 明确表示放弃，此时不应该把内容塞进别的应用。
    public static func outcome(
        operationAccepted: Bool,
        dropDistance: Double,
        reason: EndReason = .rejectedByTarget
    ) -> Outcome {
        // 目标已原生接收，不需要也不应该再粘贴一次。
        if operationAccepted {
            return .acceptedNatively
        }
        // 用户主动取消：只提示，不写入剪贴板也不粘贴。
        if reason == .cancelledByUser {
            return .cancelled
        }
        // 落点几乎与起点重合，说明是原地松手，属于取消。
        if dropDistance < cancelDistance {
            return .cancelled
        }
        return .needsSynthesizedPaste
    }

    /// 将 AppKit 屏幕纵坐标（主屏左下角为原点、Y 向上）转换为 Quartz / AX 纵坐标（主屏左上角为原点、Y 向下）。
    public static func quartzY(fromAppKitY y: Double, primaryScreenHeight: Double) -> Double {
        primaryScreenHeight - y
    }
}

/// 晾衣架的几何常量。
///
/// 横杆、挂点与卡片共用这一套数值：滚动内容被切成等宽的格子，
/// 每格宽度都是 `cardPitch`，横杆逐格铺设、卡片居中挂在格子正中，
/// 因此无论滚动到哪里挂点都在横杆上，也不需要一块与内容等宽的大画布。
///
/// 纵向坐标分两段：面板顶部是悬浮工具条的预算（`toolbarZoneHeight`），
/// 其下是滚动区（`railHeight`），横杆、挂点与卡片都画在滚动区内部。
public enum ClotheslineLayout {
    /// 卡片宽度。
    public static let cardWidth: Double = 176
    /// 卡片高度。
    public static let cardHeight: Double = 176
    /// 相邻卡片的间距。
    public static let cardSpacing: Double = 14
    /// 一格的宽度（卡片加间距）。卡片居中，左右各留半个间距。
    public static var cardPitch: Double { cardWidth + cardSpacing }
    /// 内容起点留白，容纳横杆的端帽。
    public static let leadingPadding: Double = 40
    /// 内容终点留白，容纳横杆的端帽。
    public static let trailingPadding: Double = 40

    /// 面板顶部给悬浮工具条的高度预算，位于滚动区之上。
    public static let toolbarZoneHeight: Double = 46
    /// 横杆上沿距滚动区顶部的距离，给夹子露出横杆的部分留位置。
    public static let rodInset: Double = 10
    /// 横杆粗细。
    public static let rodThickness: Double = 6
    /// 横杆下沿到卡片顶部的间隙。
    public static let hangGap: Double = 4
    /// 卡片顶部给夹子预留的内边距，避免夹子盖住头部文字。
    public static let pegClearance: Double = 16
    /// 滚动区底部给卡片阴影与悬停放大预留的高度。滚动区会裁剪溢出内容，
    /// 不留余量时放大后的卡片与选中时加重的阴影（半径 14 + 下移 5）会被切掉。
    public static let shadowAllowance: Double = 28
    /// 卡片静止时偏离竖直方向的最大角度，单位度。
    public static let maxRestingAngle: Double = 1.6

    /// 卡片顶部相对滚动区顶部的纵坐标。
    public static var cardTop: Double { rodInset + rodThickness + hangGap }

    /// 滚动区高度：横杆 + 间隙 + 卡片 + 阴影余量。
    public static var railHeight: Double { cardTop + cardHeight + shadowAllowance }

    /// 晾衣架形态需要的完整垂直高度（工具条预算 + 滚动区）。
    public static var requiredHeight: Double { toolbarZoneHeight + railHeight }

    /// 滚动内容的总宽度。
    public static func contentWidth(cardCount: Int) -> Double {
        leadingPadding + Double(max(0, cardCount)) * cardPitch + trailingPadding
    }

    /// 第 `index` 张卡片中心的横坐标，相对滚动内容左端。
    public static func clipX(index: Int) -> Double {
        leadingPadding + Double(index) * cardPitch + cardPitch / 2
    }

    /// 由种子得到卡片静止时的偏转角，范围 `-maxRestingAngle...maxRestingAngle`。
    ///
    /// 同一个种子永远得到同一个角度，因此卡片不会在重绘或滚动后抖动；
    /// 不同卡片角度各不相同，一排卡片读起来像随手挂上去的，而不是整齐的印刷品。
    public static func restingAngle(seed: UInt32) -> Double {
        let unit = Double(seed % 1_000) / 999
        return (unit * 2 - 1) * maxRestingAngle
    }
}

public enum QRCodeGridPresentation {
    public static let cardMinimumWidth = 238
    public static let cardMaximumWidth = 260
    public static let imageLength = 188
    public static let columnSpacing = 12
    public static let horizontalPadding = 16

    public static func twoColumnsFit(in panelWidth: Double) -> Bool {
        let contentWidth = panelWidth - Double(horizontalPadding * 2)
        let requiredWidth = Double(cardMinimumWidth * 2 + columnSpacing)
        return contentWidth >= requiredWidth
    }
}

public struct HotKey: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifierFlags: UInt32

    public init(keyCode: UInt32, modifierFlags: UInt32) {
        self.keyCode = keyCode
        self.modifierFlags = modifierFlags
    }

    /// Cleared slot. `keyCode == 0` is physical `A`, so unset uses `.max`.
    public static let unset = HotKey(keyCode: .max, modifierFlags: 0)

    public var isAssigned: Bool { keyCode != .max }

    public static let historyDefault = HotKey(keyCode: 9, modifierFlags: 0x0000_0800 | 0x0008_0000)
    /// ⌘1…⌘5 — paste the corresponding newest clipboard-history record.
    public static let historyItemDefaults = [18, 19, 20, 21, 23].map {
        HotKey(keyCode: UInt32($0), modifierFlags: 0x0010_0000)
    }
    /// ⌘D：仅在历史面板内收藏或取消收藏。
    public static let favoriteDefault = HotKey(keyCode: 2, modifierFlags: 0x0010_0000)
    /// 收藏直贴默认不占用全局快捷键。
    public static let favoriteItemDefaults = Array(repeating: HotKey.unset, count: 5)
    public static let todoDefault = HotKey(keyCode: 17, modifierFlags: 0x0000_0800 | 0x0008_0000)
    /// ⌥⌘P — open the collage window.
    public static let collageDefault = HotKey(keyCode: 35, modifierFlags: 0x0000_0800 | 0x0008_0000)
    /// ⌥⌘S — start region screenshot.
    public static let screenshotDefault = HotKey(keyCode: 1, modifierFlags: 0x0000_0800 | 0x0008_0000)
    /// ⌥⌘O — start region screenshot and open OCR after choosing a region.
    public static let ocrScreenshotDefault = HotKey(keyCode: 31, modifierFlags: 0x0000_0800 | 0x0008_0000)
    /// ⌘P — pin (screenshot annotate / history). Uses NSEvent.command raw value.
    public static let pinDefault = HotKey(keyCode: 35, modifierFlags: 0x0010_0000)
    /// ⌘C — copy screenshot during annotate.
    public static let copyDefault = HotKey(keyCode: 8, modifierFlags: 0x0010_0000)
    /// ⌘S — save screenshot during annotate.
    public static let screenshotSaveDefault = HotKey(keyCode: 1, modifierFlags: 0x0010_0000)
    /// S — start scrolling long screenshot during annotate.
    public static let screenshotLongCaptureDefault = HotKey(keyCode: 1, modifierFlags: 0)
    /// O — toggle OCR panel during annotate.
    public static let screenshotOCRDefault = HotKey(keyCode: 31, modifierFlags: 0)
    /// R — open region recording popover during annotate.
    public static let screenshotRecordDefault = HotKey(keyCode: 15, modifierFlags: 0)
    /// C — toggle color picker during annotate.
    public static let screenshotColorPickerDefault = HotKey(keyCode: 8, modifierFlags: 0)
    /// `,` — previous remembered screenshot region while selecting.
    public static let previousScreenshotRegionDefault = HotKey(keyCode: 43, modifierFlags: 0)
    /// `.` — next remembered screenshot region while selecting.
    public static let nextScreenshotRegionDefault = HotKey(keyCode: 47, modifierFlags: 0)

    /// Normalized modifier bits used for matching key events (command/option/control/shift only).
    public var normalizedModifierFlags: UInt32 {
        // NSEvent.ModifierFlags: command 0x100000, option 0x80000, control 0x40000, shift 0x20000
        let mask: UInt32 = 0x0010_0000 | 0x0008_0000 | 0x0004_0000 | 0x0002_0000
        return modifierFlags & mask
    }

    public func matches(keyCode eventKeyCode: UInt16, modifierFlags eventModifiers: UInt) -> Bool {
        guard isAssigned, UInt32(eventKeyCode) == keyCode else { return false }
        let eventBits = UInt32(eventModifiers) & (0x0010_0000 | 0x0008_0000 | 0x0004_0000 | 0x0002_0000)
        return eventBits == normalizedModifierFlags
    }

    /// F1–F20 的虚拟键码，按 F 编号排列。
    public static let functionKeyCodes: [UInt32] = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
        103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]

    /// 功能键离常用键位远，单独按下不会和正常输入冲突，可以不加修饰键。
    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        functionKeyCodes.contains(keyCode)
    }

    public func conflicts(with other: HotKey) -> Bool {
        guard isAssigned, other.isAssigned else { return false }
        return keyCode == other.keyCode && normalizedModifierFlags == other.normalizedModifierFlags
    }

    public static func normalizedHistoryItemHotKeys(_ hotKeys: [HotKey]) -> [HotKey] {
        var result = Array(hotKeys.prefix(historyItemDefaults.count))
        if result.count < historyItemDefaults.count {
            result.append(contentsOf: historyItemDefaults.dropFirst(result.count))
        }
        return result
    }

    /// 收藏快捷键始终保留五个槽位，缺少的槽位补为空。
    public static func normalizedFavoriteItemHotKeys(_ hotKeys: [HotKey]) -> [HotKey] {
        Array((hotKeys + favoriteItemDefaults).prefix(favoriteItemDefaults.count))
    }
}

public enum HotKeySlot: Equatable, Sendable {
    case history
    case todo
    case collage
    case screenshot
    case ocrScreenshot
    case pin
    case copy
    case previousScreenshotRegion
    case nextScreenshotRegion
    case quickAction(UUID)
    case favorite
    case screenshotSave
    case screenshotLongCapture
    case screenshotOCR
    case screenshotRecord
    case screenshotColorPicker

    /// Screenshot is never stolen by another slot.
    public var isProtected: Bool { self == .screenshot }

    public var settingsTitle: String {
        switch self {
        case .history: L("历史", "History")
        case .todo: L("待办", "Todos")
        case .collage: L("拼图", "Collage")
        case .screenshot: L("截图", "Screenshot")
        case .ocrScreenshot: L("截图 OCR", "Screenshot OCR")
        case .pin: L("贴图", "Pin")
        case .copy: L("复制", "Copy")
        case .previousScreenshotRegion: L("上一截图区域", "Prev Region")
        case .nextScreenshotRegion: L("下一截图区域", "Next Region")
        case .quickAction: L("快速操作", "Quick Action")
        case .favorite: L("收藏／取消收藏", "Favorite")
        case .screenshotSave: L("保存图片", "Save Screenshot")
        case .screenshotLongCapture: L("长截图", "Long Screenshot")
        case .screenshotOCR: L("文字识别（OCR）", "OCR Text")
        case .screenshotRecord: L("区域录屏", "Record Region")
        case .screenshotColorPicker: L("取色器", "Color Picker")
        }
    }
}

public struct HotKeyAssignmentSet: Equatable, Sendable {
    public var history: HotKey
    public var todo: HotKey
    public var collage: HotKey
    public var screenshot: HotKey
    public var ocrScreenshot: HotKey
    public var pin: HotKey
    public var copy: HotKey
    public var previousScreenshotRegion: HotKey
    public var nextScreenshotRegion: HotKey
    /// 动态快速操作槽位使用规则 ID 定位。
    public var quickActions: [QuickActionBinding]
    public var favorite: HotKey
    public var screenshotSave: HotKey
    public var screenshotLongCapture: HotKey
    public var screenshotOCR: HotKey
    public var screenshotRecord: HotKey
    public var screenshotColorPicker: HotKey

    public init(
        history: HotKey,
        todo: HotKey,
        collage: HotKey,
        screenshot: HotKey,
        ocrScreenshot: HotKey,
        pin: HotKey,
        copy: HotKey,
        previousScreenshotRegion: HotKey,
        nextScreenshotRegion: HotKey,
        quickActions: [QuickActionBinding],
        favorite: HotKey = .favoriteDefault,
        screenshotSave: HotKey = .screenshotSaveDefault,
        screenshotLongCapture: HotKey = .screenshotLongCaptureDefault,
        screenshotOCR: HotKey = .screenshotOCRDefault,
        screenshotRecord: HotKey = .screenshotRecordDefault,
        screenshotColorPicker: HotKey = .screenshotColorPickerDefault
    ) {
        self.history = history
        self.todo = todo
        self.collage = collage
        self.screenshot = screenshot
        self.ocrScreenshot = ocrScreenshot
        self.pin = pin
        self.copy = copy
        self.previousScreenshotRegion = previousScreenshotRegion
        self.nextScreenshotRegion = nextScreenshotRegion
        self.quickActions = quickActions
        self.favorite = favorite
        self.screenshotSave = screenshotSave
        self.screenshotLongCapture = screenshotLongCapture
        self.screenshotOCR = screenshotOCR
        self.screenshotRecord = screenshotRecord
        self.screenshotColorPicker = screenshotColorPicker
    }

    public static func from(settings: AppSettings) -> HotKeyAssignmentSet {
        HotKeyAssignmentSet(
            history: settings.historyHotKey,
            todo: settings.todoHotKey,
            collage: settings.collageHotKey,
            screenshot: settings.screenshotHotKey,
            ocrScreenshot: settings.ocrScreenshotHotKey,
            pin: settings.pinHotKey,
            copy: settings.copyHotKey,
            previousScreenshotRegion: settings.previousScreenshotRegionHotKey,
            nextScreenshotRegion: settings.nextScreenshotRegionHotKey,
            quickActions: settings.quickActions,
            favorite: settings.favoriteHotKey,
            screenshotSave: settings.screenshotSaveHotKey,
            screenshotLongCapture: settings.screenshotLongCaptureHotKey,
            screenshotOCR: settings.screenshotOCRHotKey,
            screenshotRecord: settings.screenshotRecordHotKey,
            screenshotColorPicker: settings.screenshotColorPickerHotKey
        )
    }

    public var allSlots: [HotKeySlot] {
        [
            .screenshot, .ocrScreenshot, .history, .todo, .collage,
            .pin, .copy, .previousScreenshotRegion, .nextScreenshotRegion
        ] + quickActions.map { .quickAction($0.id) } + [
            .favorite,
            .screenshotSave, .screenshotLongCapture, .screenshotOCR,
            .screenshotRecord, .screenshotColorPicker
        ]
    }

    public func hotKey(for slot: HotKeySlot) -> HotKey {
        switch slot {
        case .history: return history
        case .todo: return todo
        case .collage: return collage
        case .screenshot: return screenshot
        case .ocrScreenshot: return ocrScreenshot
        case .pin: return pin
        case .copy: return copy
        case .previousScreenshotRegion: return previousScreenshotRegion
        case .nextScreenshotRegion: return nextScreenshotRegion
        case .quickAction(let id):
            return quickActions.first { $0.id == id }?.hotKey ?? .unset
        case .favorite: return favorite
        case .screenshotSave: return screenshotSave
        case .screenshotLongCapture: return screenshotLongCapture
        case .screenshotOCR: return screenshotOCR
        case .screenshotRecord: return screenshotRecord
        case .screenshotColorPicker: return screenshotColorPicker
        }
    }

    public mutating func set(_ hotKey: HotKey, for slot: HotKeySlot) {
        switch slot {
        case .history: history = hotKey
        case .todo: todo = hotKey
        case .collage: collage = hotKey
        case .screenshot: screenshot = hotKey
        case .ocrScreenshot: ocrScreenshot = hotKey
        case .pin: pin = hotKey
        case .copy: copy = hotKey
        case .previousScreenshotRegion: previousScreenshotRegion = hotKey
        case .nextScreenshotRegion: nextScreenshotRegion = hotKey
        case .quickAction(let id):
            if let index = quickActions.firstIndex(where: { $0.id == id }) {
                quickActions[index].hotKey = hotKey
            }
        case .favorite: favorite = hotKey
        case .screenshotSave: screenshotSave = hotKey
        case .screenshotLongCapture: screenshotLongCapture = hotKey
        case .screenshotOCR: screenshotOCR = hotKey
        case .screenshotRecord: screenshotRecord = hotKey
        case .screenshotColorPicker: screenshotColorPicker = hotKey
        }
    }

    /// 冲突反馈展示规则含义，不展示内部 ID。
    public func settingsTitle(for slot: HotKeySlot) -> String {
        if case .quickAction(let id) = slot {
            return quickActions.first { $0.id == id }?.title ?? slot.settingsTitle
        }
        return slot.settingsTitle
    }

    public func occupiedSlots(matching candidate: HotKey) -> [HotKeySlot] {
        allSlots.filter { self.hotKey(for: $0).conflicts(with: candidate) }
    }
}

public struct HotKeyAssignResult: Equatable, Sendable {
    public var set: HotKeyAssignmentSet
    public var cleared: [HotKeySlot]
    public var rejected: Bool
    public var blockedBy: HotKeySlot?
}

public enum HotKeyAssignmentPolicy {
    /// Last write wins, except screenshot cannot be taken by another slot.
    public static func assign(
        _ hotKey: HotKey,
        to slot: HotKeySlot,
        in set: HotKeyAssignmentSet
    ) -> HotKeyAssignResult {
        var next = set
        if !hotKey.isAssigned {
            next.set(.unset, for: slot)
            return HotKeyAssignResult(set: next, cleared: [], rejected: false, blockedBy: nil)
        }
        let occupants = next.occupiedSlots(matching: hotKey).filter { $0 != slot }
        if !slot.isProtected, let blockedBy = occupants.first(where: \.isProtected) {
            return HotKeyAssignResult(set: set, cleared: [], rejected: true, blockedBy: blockedBy)
        }
        next.set(hotKey, for: slot)
        var cleared: [HotKeySlot] = []
        for occupant in occupants where !occupant.isProtected {
            next.set(.unset, for: occupant)
            cleared.append(occupant)
        }
        return HotKeyAssignResult(set: next, cleared: cleared, rejected: false, blockedBy: nil)
    }

    /// Load/apply safety net: screenshot stays, colliding slots are cleared.
    public static func sanitizeLoaded(_ set: HotKeyAssignmentSet) -> (set: HotKeyAssignmentSet, cleared: [HotKeySlot]) {
        var next = set
        var used: [HotKeyConflictPolicy.Token] = []
        var cleared: [HotKeySlot] = []
        for slot in set.allSlots {
            let current = next.hotKey(for: slot)
            guard current.isAssigned else { continue }
            let token = HotKeyConflictPolicy.token(current)
            if used.contains(token) {
                next.set(.unset, for: slot)
                cleared.append(slot)
            } else {
                used.append(token)
            }
        }
        return (next, cleared)
    }
}

public enum HotKeyConflictPolicy {
    public static func areDistinct(_ hotKeys: [HotKey]) -> Bool {
        let assigned = hotKeys.filter(\.isAssigned)
        return Set(assigned.map(token)).count == assigned.count
    }

    struct Token: Hashable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    static func token(_ hotKey: HotKey) -> Token {
        Token(keyCode: hotKey.keyCode, modifiers: hotKey.normalizedModifierFlags)
    }
}
