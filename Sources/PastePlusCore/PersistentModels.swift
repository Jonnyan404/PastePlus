import Foundation

public enum PersistentDatabaseError: Error, Equatable {
    case unsupportedSchemaVersion(Int)
}

public struct PersistentClipboardRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var kindRawValue: String
    public var preview: String
    public var text: String?
    public var urlString: String?
    public var imagePath: String?
    public var sourceApplicationName: String?
    public var sourceApplicationBundleIdentifier: String?
    public var contentHash: String
    public var createdAt: Date
    public var lastUsedAt: Date?
    /// 旧数据缺少此字段时默认未收藏。
    public var favoritedAt: Date?

    public init(record: ClipboardRecord) {
        id = record.id
        kindRawValue = record.kind.rawValue
        preview = record.preview
        text = record.text
        urlString = record.urlString
        imagePath = record.imagePath
        sourceApplicationName = record.sourceApplicationName
        sourceApplicationBundleIdentifier = record.sourceApplicationBundleIdentifier
        contentHash = record.contentHash
        createdAt = record.createdAt
        lastUsedAt = record.lastUsedAt
        favoritedAt = record.favoritedAt
    }

    public var domainRecord: ClipboardRecord {
        ClipboardRecord(
            id: id,
            kind: ClipboardKind(rawValue: kindRawValue) ?? .text,
            preview: preview,
            text: text,
            urlString: urlString,
            imagePath: imagePath,
            sourceApplicationName: sourceApplicationName,
            sourceApplicationBundleIdentifier: sourceApplicationBundleIdentifier,
            contentHash: contentHash,
            createdAt: createdAt,
            lastUsedAt: lastUsedAt,
            favoritedAt: favoritedAt
        )
    }
}

public struct PersistentTodoItem: Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var isCompleted: Bool
    public var categoryPath: String
    public var externalLinkString: String?
    public var priorityRawValue: String
    public var dueDate: Date?
    public var sourceRecordID: UUID?
    public var createdAt: Date

    public init(todo: TodoItem) {
        id = todo.id
        title = todo.title
        detail = todo.detail
        isCompleted = todo.isCompleted
        categoryPath = todo.categoryPath
        externalLinkString = todo.externalLinkString
        priorityRawValue = todo.priority.rawValue
        dueDate = todo.dueDate
        sourceRecordID = todo.sourceRecordID
        createdAt = todo.createdAt
    }

    public var domainTodo: TodoItem {
        TodoItem(
            id: id,
            title: title,
            detail: detail,
            isCompleted: isCompleted,
            categoryPath: categoryPath,
            externalLinkString: externalLinkString,
            priority: TodoPriority(rawValue: priorityRawValue) ?? .normal,
            dueDate: dueDate,
            sourceRecordID: sourceRecordID,
            createdAt: createdAt
        )
    }
}

public struct PersistentQRCodeRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var content: String
    public var imagePath: String
    public var sourceRecordID: UUID?
    public var createdAt: Date

    public init(record: QRCodeRecord) {
        id = record.id
        content = record.content
        imagePath = record.imagePath
        sourceRecordID = record.sourceRecordID
        createdAt = record.createdAt
    }

    public var domainRecord: QRCodeRecord {
        QRCodeRecord(
            id: id,
            content: content,
            imagePath: imagePath,
            sourceRecordID: sourceRecordID,
            createdAt: createdAt
        )
    }
}

public struct PersistentSettings: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var historyLimits: ClipboardHistoryLimits
    /// Legacy fields remain encoded for one release so older PastePlus builds can still read
    /// settings if a user rolls back.  New builds prefer `historyLimits`.
    public var retentionDays: Int
    public var isMonitoringPaused: Bool
    public var autoHidePanels: Bool
    public var maxImageBytes: Int
    public var historyHotKey: HotKey
    /// 新版统一规则；旧直贴字段仅供回退版本读取。
    public var quickActions: [QuickActionBinding]
    public var historyItemHotKeys: [HotKey]
    public var favoriteHotKey: HotKey
    public var favoriteItemHotKeys: [HotKey]
    public var todoHotKey: HotKey
    public var collageHotKey: HotKey
    public var screenshotHotKey: HotKey
    public var ocrScreenshotHotKey: HotKey
    public var pinHotKey: HotKey
    public var copyHotKey: HotKey
    public var screenshotSaveHotKey: HotKey
    public var screenshotLongCaptureHotKey: HotKey
    public var screenshotOCRHotKey: HotKey
    public var screenshotRecordHotKey: HotKey
    public var screenshotColorPickerHotKey: HotKey
    public var previousScreenshotRegionHotKey: HotKey
    public var nextScreenshotRegionHotKey: HotKey
    public var recentScreenshotRegions: ScreenshotRegionMemory
    public var rememberScreenshotScreen: Bool
    public var pickedColorFormat: PickedColorFormat
    public var favoriteCollageTemplateIDs: [String]
    public var collageStyle: CollageStyle
    public var collageExportScale: CollageExportScale
    public var lastCollageTemplateID: String
    public var screenshotStyle: ScreenshotStyle
    /// Default directory for exported images and downloads; empty falls back to system Downloads.
    public var exportDirectoryPath: String
    /// Default directory for exported Markdown collection folders; empty falls back to system Downloads.
    public var markdownExportDirectoryPath: String
    public var screenRecordSettings: ScreenRecordSettings
    public var theme: AppTheme
    /// 界面语言；旧版本配置缺失该字段时回落到跟随系统。
    public var language: AppLanguage
    /// 历史面板形态；旧版本配置缺失该字段时回落到标准卡片栏。
    public var historyPanelStyle: HistoryPanelStyle
    /// 面板贴靠边缘；旧版本配置缺失时回落到历史在底部、待办在右侧。
    public var historyPanelPlacement: HistoryPanelPlacement
    public var todoPanelPlacement: TodoPanelPlacement
    /// 每个半透明主题的表面不透明度，键是主题的 rawValue；旧版本没有这个字段。
    public var themeSurfaceSolidity: [String: Double]
    /// 历史面板自定义背景图配置；旧版本缺失时默认关闭。
    public var panelBackdrop: PanelBackdropSettings
    /// 操作音效反馈配置；旧版本缺失时默认关闭。
    public var soundFeedback: SoundFeedbackSettings
    /// 历史面板自定义标签页配置；旧版本缺失时回落到默认全部显示。
    public var historyTabs: HistoryTabSettings
    /// 待办快捷键在历史面板内打开待办标签页；旧版本缺失时默认关闭。
    public var openTodoInHistoryPanel: Bool
    /// 上次历史面板停留的标签页；旧版本缺失或未知值时为 nil。
    public var lastHistoryTab: HistoryFilter?
    /// Retained for rollback compatibility with builds that predate named themes.
    public var appearance: AppAppearance

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case historyLimits
        case retentionDays
        case isMonitoringPaused
        case autoHidePanels
        case maxImageBytes
        case historyHotKey
        case quickActions
        case historyItemHotKeys
        case favoriteHotKey
        case favoriteItemHotKeys
        case todoHotKey
        case collageHotKey
        case screenshotHotKey
        case ocrScreenshotHotKey
        case pinHotKey
        case copyHotKey
        case screenshotSaveHotKey
        case screenshotLongCaptureHotKey
        case screenshotOCRHotKey
        case screenshotRecordHotKey
        case screenshotColorPickerHotKey
        case previousScreenshotRegionHotKey
        case nextScreenshotRegionHotKey
        case recentScreenshotRegions
        case rememberScreenshotScreen
        case pickedColorFormat
        case favoriteCollageTemplateIDs
        case collageStyle
        case collageExportScale
        case lastCollageTemplateID
        case screenshotStyle
        case exportDirectoryPath
        case markdownExportDirectoryPath
        case screenRecordSettings
        case theme
        case language
        case historyPanelStyle
        case historyPanelPlacement
        case todoPanelPlacement
        case themeSurfaceSolidity
        case panelBackdrop
        case soundFeedback
        case historyTabs
        case openTodoInHistoryPanel
        case lastHistoryTab
        case appearance
    }

    public init(settings: AppSettings = AppSettings()) {
        schemaVersion = Self.currentSchemaVersion
        historyLimits = settings.historyLimits
        retentionDays = settings.retentionDays
        isMonitoringPaused = settings.isMonitoringPaused
        autoHidePanels = settings.autoHidePanels
        maxImageBytes = settings.maxImageBytes
        historyHotKey = settings.historyHotKey
        quickActions = settings.quickActions
        historyItemHotKeys = (1...5).map {
            QuickActionBinding.pasteHotKey(source: .all, position: $0, in: settings.quickActions)
        }
        favoriteHotKey = settings.favoriteHotKey
        favoriteItemHotKeys = (1...5).map {
            QuickActionBinding.pasteHotKey(source: .favorites, position: $0, in: settings.quickActions)
        }
        todoHotKey = settings.todoHotKey
        collageHotKey = settings.collageHotKey
        screenshotHotKey = settings.screenshotHotKey
        ocrScreenshotHotKey = settings.ocrScreenshotHotKey
        pinHotKey = settings.pinHotKey
        copyHotKey = settings.copyHotKey
        screenshotSaveHotKey = settings.screenshotSaveHotKey
        screenshotLongCaptureHotKey = settings.screenshotLongCaptureHotKey
        screenshotOCRHotKey = settings.screenshotOCRHotKey
        screenshotRecordHotKey = settings.screenshotRecordHotKey
        screenshotColorPickerHotKey = settings.screenshotColorPickerHotKey
        previousScreenshotRegionHotKey = settings.previousScreenshotRegionHotKey
        nextScreenshotRegionHotKey = settings.nextScreenshotRegionHotKey
        recentScreenshotRegions = settings.recentScreenshotRegions
        rememberScreenshotScreen = settings.rememberScreenshotScreen
        pickedColorFormat = settings.pickedColorFormat
        favoriteCollageTemplateIDs = settings.favoriteCollageTemplateIDs
        collageStyle = settings.collageStyle
        collageExportScale = settings.collageExportScale
        lastCollageTemplateID = settings.lastCollageTemplateID
        screenshotStyle = settings.screenshotStyle
        exportDirectoryPath = settings.exportDirectoryPath
        markdownExportDirectoryPath = settings.markdownExportDirectoryPath
        screenRecordSettings = settings.screenRecordSettings
        theme = settings.theme
        language = settings.language
        historyPanelStyle = settings.historyPanelStyle
        historyPanelPlacement = settings.historyPanelPlacement
        todoPanelPlacement = settings.todoPanelPlacement
        themeSurfaceSolidity = Dictionary(
            uniqueKeysWithValues: settings.themeSurfaceSolidity.map { ($0.key.rawValue, ThemeSurfaceOpacity.clamped($0.value)) }
        )
        panelBackdrop = settings.panelBackdrop.clamped()
        soundFeedback = settings.soundFeedback.clamped()
        let normalizedHistoryTabs = settings.historyTabs.normalized()
        historyTabs = normalizedHistoryTabs
        openTodoInHistoryPanel = normalizedHistoryTabs.containsTodos ? settings.openTodoInHistoryPanel : false
        lastHistoryTab = settings.lastHistoryTab
        appearance = settings.theme.appearance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= Self.currentSchemaVersion else {
            throw PersistentDatabaseError.unsupportedSchemaVersion(schemaVersion)
        }
        let legacyRetentionDays = try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 30
        isMonitoringPaused = try container.decodeIfPresent(Bool.self, forKey: .isMonitoringPaused) ?? false
        autoHidePanels = try container.decodeIfPresent(Bool.self, forKey: .autoHidePanels) ?? true
        let legacyMaxImageBytes = try container.decodeIfPresent(Int.self, forKey: .maxImageBytes) ?? 10 * 1024 * 1024
        let legacyLimits = ClipboardHistoryLimits.legacy(
            retentionDays: legacyRetentionDays,
            maxImageBytes: legacyMaxImageBytes
        )
        let decodedLimits = (try? container.decodeIfPresent(ClipboardHistoryLimits.self, forKey: .historyLimits)) ?? legacyLimits
        historyLimits = (try? decodedLimits.validated()) ?? ClipboardHistoryLimits.legacy(
            retentionDays: legacyRetentionDays,
            maxImageBytes: legacyMaxImageBytes
        )
        retentionDays = historyLimits.retentionDays
        maxImageBytes = Int(min(historyLimits.maximumImageBytes, Int64(Int.max)))
        historyHotKey = try container.decodeIfPresent(HotKey.self, forKey: .historyHotKey) ?? .historyDefault
        historyItemHotKeys = HotKey.normalizedHistoryItemHotKeys(
            try container.decodeIfPresent([HotKey].self, forKey: .historyItemHotKeys)
                ?? HotKey.historyItemDefaults
        )
        favoriteHotKey = try container.decodeIfPresent(HotKey.self, forKey: .favoriteHotKey) ?? .favoriteDefault
        favoriteItemHotKeys = HotKey.normalizedFavoriteItemHotKeys(
            try container.decodeIfPresent([HotKey].self, forKey: .favoriteItemHotKeys) ?? HotKey.favoriteItemDefaults
        )
        quickActions = try container.decodeIfPresent([QuickActionBinding].self, forKey: .quickActions)
            ?? QuickActionBinding.migrating(history: historyItemHotKeys, favorites: favoriteItemHotKeys)
        guard Set(quickActions.map(\.id)).count == quickActions.count else {
            throw DecodingError.dataCorruptedError(
                forKey: .quickActions, in: container, debugDescription: L("快速操作 ID 重复", "Duplicate quick action ID")
            )
        }
        todoHotKey = try container.decodeIfPresent(HotKey.self, forKey: .todoHotKey) ?? .todoDefault
        collageHotKey = try container.decodeIfPresent(HotKey.self, forKey: .collageHotKey) ?? .collageDefault
        screenshotHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotHotKey) ?? .screenshotDefault
        ocrScreenshotHotKey = try container.decodeIfPresent(HotKey.self, forKey: .ocrScreenshotHotKey)
            ?? .ocrScreenshotDefault
        pinHotKey = try container.decodeIfPresent(HotKey.self, forKey: .pinHotKey) ?? .pinDefault
        copyHotKey = try container.decodeIfPresent(HotKey.self, forKey: .copyHotKey) ?? .copyDefault
        screenshotSaveHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotSaveHotKey)
            ?? .screenshotSaveDefault
        screenshotLongCaptureHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotLongCaptureHotKey)
            ?? .screenshotLongCaptureDefault
        screenshotOCRHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotOCRHotKey)
            ?? .screenshotOCRDefault
        screenshotRecordHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotRecordHotKey)
            ?? .screenshotRecordDefault
        screenshotColorPickerHotKey = try container.decodeIfPresent(HotKey.self, forKey: .screenshotColorPickerHotKey)
            ?? .screenshotColorPickerDefault
        previousScreenshotRegionHotKey = try container.decodeIfPresent(HotKey.self, forKey: .previousScreenshotRegionHotKey)
            ?? .previousScreenshotRegionDefault
        nextScreenshotRegionHotKey = try container.decodeIfPresent(HotKey.self, forKey: .nextScreenshotRegionHotKey)
            ?? .nextScreenshotRegionDefault
        recentScreenshotRegions = try container.decodeIfPresent(ScreenshotRegionMemory.self, forKey: .recentScreenshotRegions)
            ?? .empty
        rememberScreenshotScreen = try container.decodeIfPresent(Bool.self, forKey: .rememberScreenshotScreen) ?? false
        pickedColorFormat = try container.decodeIfPresent(PickedColorFormat.self, forKey: .pickedColorFormat) ?? .hex
        favoriteCollageTemplateIDs = try container.decodeIfPresent([String].self, forKey: .favoriteCollageTemplateIDs) ?? []
        collageStyle = try container.decodeIfPresent(CollageStyle.self, forKey: .collageStyle) ?? .default
        collageExportScale = try container.decodeIfPresent(CollageExportScale.self, forKey: .collageExportScale) ?? .x2
        lastCollageTemplateID = try container.decodeIfPresent(String.self, forKey: .lastCollageTemplateID)
            ?? CollageTemplateCatalog.default.id
        screenshotStyle = try container.decodeIfPresent(ScreenshotStyle.self, forKey: .screenshotStyle) ?? .default
        exportDirectoryPath = try container.decodeIfPresent(String.self, forKey: .exportDirectoryPath) ?? ""
        markdownExportDirectoryPath = try container.decodeIfPresent(String.self, forKey: .markdownExportDirectoryPath) ?? ""
        screenRecordSettings = try container.decodeIfPresent(ScreenRecordSettings.self, forKey: .screenRecordSettings) ?? .default
        let legacyAppearance = try container.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .dark
        theme = (try? container.decodeIfPresent(AppTheme.self, forKey: .theme))
            ?? AppTheme(legacyAppearance: legacyAppearance)
        language = (try? container.decodeIfPresent(AppLanguage.self, forKey: .language))
            ?? .system
        historyPanelStyle = (try? container.decodeIfPresent(HistoryPanelStyle.self, forKey: .historyPanelStyle))
            ?? .cards
        historyPanelPlacement = (try? container.decodeIfPresent(HistoryPanelPlacement.self, forKey: .historyPanelPlacement))
            ?? .bottom
        todoPanelPlacement = (try? container.decodeIfPresent(TodoPanelPlacement.self, forKey: .todoPanelPlacement))
            ?? .right
        themeSurfaceSolidity = (try? container.decodeIfPresent([String: Double].self, forKey: .themeSurfaceSolidity)) ?? [:]
        panelBackdrop = (try? container.decodeIfPresent(PanelBackdropSettings.self, forKey: .panelBackdrop))?.clamped() ?? .default
        soundFeedback = (try? container.decodeIfPresent(SoundFeedbackSettings.self, forKey: .soundFeedback))?.clamped() ?? .default
        historyTabs = (try? container.decodeIfPresent(HistoryTabSettings.self, forKey: .historyTabs))?.normalized() ?? .default
        let decodedOpenTodoInHistoryPanel = (try? container.decodeIfPresent(Bool.self, forKey: .openTodoInHistoryPanel)) ?? false
        openTodoInHistoryPanel = historyTabs.containsTodos ? decodedOpenTodoInHistoryPanel : false
        let rawLastHistoryTab = try? container.decodeIfPresent(String.self, forKey: .lastHistoryTab)
        lastHistoryTab = rawLastHistoryTab.flatMap(HistoryFilter.init(rawValue:))
        appearance = theme.appearance
    }

    public var domainSettings: AppSettings {
        AppSettings(
            retentionDays: historyLimits.retentionDays,
            isMonitoringPaused: isMonitoringPaused,
            autoHidePanels: autoHidePanels,
            maxImageBytes: Int(min(historyLimits.maximumImageBytes, Int64(Int.max))),
            historyLimits: historyLimits,
            historyHotKey: historyHotKey,
            quickActions: quickActions,
            favoriteHotKey: favoriteHotKey,
            todoHotKey: todoHotKey,
            collageHotKey: collageHotKey,
            screenshotHotKey: screenshotHotKey,
            ocrScreenshotHotKey: ocrScreenshotHotKey,
            pinHotKey: pinHotKey,
            copyHotKey: copyHotKey,
            screenshotSaveHotKey: screenshotSaveHotKey,
            screenshotLongCaptureHotKey: screenshotLongCaptureHotKey,
            screenshotOCRHotKey: screenshotOCRHotKey,
            screenshotRecordHotKey: screenshotRecordHotKey,
            screenshotColorPickerHotKey: screenshotColorPickerHotKey,
            previousScreenshotRegionHotKey: previousScreenshotRegionHotKey,
            nextScreenshotRegionHotKey: nextScreenshotRegionHotKey,
            recentScreenshotRegions: recentScreenshotRegions,
            rememberScreenshotScreen: rememberScreenshotScreen,
            pickedColorFormat: pickedColorFormat,
            favoriteCollageTemplateIDs: favoriteCollageTemplateIDs,
            collageStyle: collageStyle,
            collageExportScale: collageExportScale,
            lastCollageTemplateID: lastCollageTemplateID,
            screenshotStyle: screenshotStyle,
            exportDirectoryPath: exportDirectoryPath,
            markdownExportDirectoryPath: markdownExportDirectoryPath,
            screenRecordSettings: screenRecordSettings,
            theme: theme,
            language: language,
            historyPanelStyle: historyPanelStyle,
            historyPanelPlacement: historyPanelPlacement,
            todoPanelPlacement: todoPanelPlacement,
            panelBackdrop: panelBackdrop,
            soundFeedback: soundFeedback.clamped(),
            historyTabs: historyTabs,
            openTodoInHistoryPanel: openTodoInHistoryPanel,
            lastHistoryTab: lastHistoryTab
        ).withThemeSurfaceSolidity(themeSurfaceSolidity)
    }
}

private extension AppSettings {
    func withThemeSurfaceSolidity(_ stored: [String: Double]) -> AppSettings {
        var settings = self
        for (key, value) in stored {
            guard let theme = AppTheme(rawValue: key) else { continue }
            settings.themeSurfaceSolidity[theme] = ThemeSurfaceOpacity.clamped(value)
        }
        return settings
    }
}

public struct PersistentDatabase: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var records: [PersistentClipboardRecord]
    public var todos: [PersistentTodoItem]
    public var qrCodes: [PersistentQRCodeRecord]
    public var settings: PersistentSettings

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case records
        case todos
        case qrCodes
        case settings
    }

    public init(
        schemaVersion: Int = PersistentDatabase.currentSchemaVersion,
        records: [PersistentClipboardRecord] = [],
        todos: [PersistentTodoItem] = [],
        qrCodes: [PersistentQRCodeRecord] = [],
        settings: PersistentSettings = PersistentSettings()
    ) {
        self.schemaVersion = schemaVersion
        self.records = records
        self.todos = todos
        self.qrCodes = qrCodes
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard schemaVersion <= Self.currentSchemaVersion else {
            throw PersistentDatabaseError.unsupportedSchemaVersion(schemaVersion)
        }
        records = try container.decodeIfPresent([PersistentClipboardRecord].self, forKey: .records) ?? []
        todos = try container.decodeIfPresent([PersistentTodoItem].self, forKey: .todos) ?? []
        qrCodes = try container.decodeIfPresent([PersistentQRCodeRecord].self, forKey: .qrCodes) ?? []
        settings = try container.decodeIfPresent(PersistentSettings.self, forKey: .settings) ?? PersistentSettings()
    }
}
