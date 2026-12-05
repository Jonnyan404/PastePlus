import AppKit
import PastePlusCore
import CoreGraphics
import SwiftUI

/// 启动时接入的系统能力。正式版全部开启；调试版可以用启动参数关掉，避免和正式版抢快捷键、菜单栏图标或剪贴板。
struct SystemIntegrations {
    var updates = true
    var statusItem = true
    var clipboardMonitor = true
    var hotKeys = true
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var statusItemRightClickMenu: NSMenu?
    private let appState = AppState()
    private let clipboardCoordinator = ClipboardCoordinator.shared
    private var hotKeyManager: HotKeyManager?
    private var historyPanel: FloatingPanelController?
    private var todoPanel: FloatingPanelController?
    private var settingsPanel: FloatingPanelController?
    private var collagePanel: FloatingPanelController?
    private var menuBarDropdown: MenuBarDropdownController?
    private let updateManager = UpdateManager()
    private var pasteTargetApplication: NSRunningApplication?
    private let externalApplicationTracker = ExternalApplicationTracker()
    private let screenshotController = ScreenshotCaptureController()
    #if PASTEPLUS_DEBUG_TOOLS
    private let debugTools: DebugToolsSession

    init(debugTools: DebugToolsSession) {
        self.debugTools = debugTools
        super.init()
    }
    #endif

    private var systemIntegrations: SystemIntegrations {
        #if PASTEPLUS_DEBUG_TOOLS
        debugTools.systemIntegrations
        #else
        SystemIntegrations()
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagnosticLogger.info(.launch, "applicationDidFinishLaunching")
        NSApplication.shared.setActivationPolicy(.accessory)
        installStandardEditMenu()
        let integrations = systemIntegrations
        appState.load()
        AppNotificationCenter.shared.configure(onOpenUpdate: { [weak self] in
            self?.updateManager.checkForUpdates()
        })
        if integrations.updates {
            if updateManager.isConfigured {
                DiagnosticLogger.info(.launch, "Sparkle updater configured")
            }
            updateManager.isBusy = { [weak self] in self?.isBusyForAutomaticUpdate ?? false }
            updateManager.start()
        }
        DiagnosticLogger.recordSessionStart(appState: appState)
        appState.refreshLaunchAtLoginStatus()
        appState.cleanupExpiredRecords()

        configurePanels()
        applyThemeSetting()
        if integrations.statusItem {
            configureStatusItem()
        }
        applyLanguageSetting()

        clipboardCoordinator.configure(appState: appState)
        ScreenshotPinBoard.shared.configure(appState: appState)
        if integrations.clipboardMonitor {
            clipboardCoordinator.start()
        }

        screenshotController.configure(
            appState: appState,
            onPermissionNeeded: { [weak self] in self?.showSettingsPanel() }
        )
        #if PASTEPLUS_DEBUG_TOOLS
        screenshotController.allowSelfSnap = debugTools.options.allowSelfSnap
        #endif

        if integrations.hotKeys {
            hotKeyManager = HotKeyManager(
                assignments: HotKeyAssignmentSet.from(settings: appState.settings),
                onHistory: { [weak self] in self?.showHistoryPanel() },
                onTodo: { [weak self] in self?.handleTodoHotKey() },
                onCollage: { [weak self] in self?.showCollagePanel() },
                onScreenshot: { [weak self] in self?.startScreenshot() },
                onOCRScreenshot: { [weak self] in self?.startScreenshot(autoOpenOCR: true) },
                onQuickAction: { [weak self] binding in self?.performQuickAction(binding) }
            )
            hotKeyManager?.onRegistrationFailure = { [weak self] message in
                self?.appState.hotKeyMessage = message
            }
            _ = hotKeyManager?.start()
            ShortcutRecordingState.shared.onRecordingChange = { [weak hotKeyManager] recording in
                hotKeyManager?.setSuspended(recording)
            }
            appState.onHotKeysRequested = { [weak self] assignments in
                self?.hotKeyManager?.update(assignments) ?? false
            }
        }
        SoundFeedbackManager.shared.updateSettings(appState.settings.soundFeedback)
        appState.onSettingsChanged = { [weak self] change, settings in
            if change.autoHideChanged {
                self?.applyAutoHideSetting()
            }
            if change.themeChanged {
                self?.applyThemeSetting()
            }
            if change.languageChanged {
                self?.applyLanguageSetting()
            }
            if change.historyPanelStyleChanged {
                self?.configureHistoryPanelContent()
                self?.scheduleHistoryPanelPrewarm()
            }
            if change.panelPlacementChanged {
                self?.applyPanelPlacementSettings()
            }
            if change.soundFeedbackChanged {
                SoundFeedbackManager.shared.updateSettings(settings.soundFeedback)
            }
        }
        #if PASTEPLUS_DEBUG_TOOLS
        debugTools.didFinishLaunching(appDelegate: self, appState: appState)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        #if PASTEPLUS_DEBUG_TOOLS
        debugTools.stopControlPlane()
        #endif
        clipboardCoordinator.stop()
        appState.flushPendingSave()
        appState.cancelActiveExports()
        appState.closePersistence()
        #if PASTEPLUS_DEBUG_TOOLS
        debugTools.releaseInstanceLock()
        #endif
    }

    private func configurePanels() {
        historyPanel = FloatingPanelController(
            title: L("复制历史", "Clipboard History"),
            size: NSSize(width: 720, height: 520),
            presentation: historyPanelPresentation
        )
        todoPanel = FloatingPanelController(
            title: L("待办", "Todos"),
            size: NSSize(width: 760, height: 540),
            presentation: todoPanelPresentation
        )
        settingsPanel = FloatingPanelController(
            title: L("设置", "Settings"),
            size: NSSize(width: 668, height: 460),
            backgroundStyle: .settings
        )
        collagePanel = FloatingPanelController(
            title: L("拼图", "Collage"),
            size: NSSize(width: 1100, height: 720),
            backgroundStyle: .settings
        )
        menuBarDropdown = MenuBarDropdownController()
        applyAutoHideSetting()

        configureHistoryPanelContent()
        scheduleHistoryPanelPrewarm()
        todoPanel?.setContent(
            TodoPanelView(
                appState: appState,
                onTogglePinned: { [weak self] isPinned in
                    self?.todoPanel?.setPinned(isPinned)
                },
                onClose: { [weak self] in self?.todoPanel?.hide() },
                onAutoHideSuspensionChange: { [weak self] suspended in
                    self?.todoPanel?.setAutoHideSuspended(suspended)
                }
            )
        )
        settingsPanel?.setContent(
            SettingsPanelView(
                appState: appState,
                updates: updateManager
            )
        )
        collagePanel?.setContent(
            CollagePanelView(
                appState: appState,
                onClose: { [weak self] in self?.collagePanel?.hide() }
            )
        )
        menuBarDropdown?.setContent(
            MenuBarDropdownView(
                appState: appState,
                session: menuBarDropdown?.session ?? MenuBarDropdownSession(),
                onPaste: { [weak self] record in
                    let target = self?.resolvedPasteTarget
                    self?.menuBarDropdown?.hide()
                    self?.paste(record, targetApplication: target, source: "menu")
                },
                onOpenSettings: { [weak self] in
                    self?.menuBarDropdown?.hide()
                    self?.showSettingsPanel()
                },
                onClose: { [weak self] in
                    self?.menuBarDropdown?.hide()
                }
            )
        )
    }

    /// Accessory apps ship without an Edit menu, so standard text shortcuts never dispatch.
    private func installStandardEditMenu() {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: L("编辑", "Edit"))
        editItem.submenu = editMenu
        editMenu.addItem(NSMenuItem(title: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: L("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
    }

    private func buildStatusItemRightClickMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: L("设置", "Settings"), action: #selector(showSettingsPanelAction), keyEquivalent: ","))
        let updateItem = NSMenuItem(title: L("检查更新…", "Check for Updates…"), action: #selector(checkForUpdatesAction), keyEquivalent: "")
        updateItem.isEnabled = updateManager.isConfigured
        menu.addItem(updateItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("退出", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    private func applyLanguageSetting() {
        switch appState.settings.language {
        case .system:
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .zhHans:
            UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en:
            UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
        installStandardEditMenu()
        historyPanel?.setTitle(L("复制历史", "Clipboard History"))
        todoPanel?.setTitle(L("待办", "Todos"))
        settingsPanel?.setTitle(L("设置", "Settings"))
        collagePanel?.setTitle(L("拼图", "Collage"))
        statusItem?.button?.toolTip = MenuBarPresentation.default.accessibilityDescription
        statusItemRightClickMenu = buildStatusItemRightClickMenu()
    }

    private func configureStatusItem() {
        DiagnosticLogger.info(.launch, "configureStatusItem begin")
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let presentation = MenuBarPresentation.default
        if let sourceImage = PastePlusBrandAssets.menuBarTemplateImage,
           let image = sourceImage.copy() as? NSImage {
            // 品牌模板图标由系统着色，自动适应深色与浅色菜单栏。
            image.size = NSSize(width: 18, height: 18)
            image.isTemplate = true
            item.button?.image = image
            item.button?.imageScaling = .scaleProportionallyDown
            item.button?.imagePosition = .imageOnly
            DiagnosticLogger.info(.launch, "statusItem brand template loaded")
        } else if let image = NSImage(
            systemSymbolName: presentation.symbolName,
            accessibilityDescription: presentation.accessibilityDescription
        ) {
            DiagnosticLogger.warn(.launch, "statusItem app icon missing, using \(presentation.symbolName)")
            image.isTemplate = true
            item.button?.image = image
            item.button?.imagePosition = .imageOnly
        } else {
            DiagnosticLogger.warn(.launch, "statusItem image missing, using CT fallback")
            item.button?.title = L("剪", "PP")
        }
        item.button?.toolTip = presentation.accessibilityDescription
        DiagnosticLogger.info(.launch, "statusItem button exists: \(item.button != nil)")

        statusItemRightClickMenu = buildStatusItemRightClickMenu()

        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        // 菜单栏排布要等几轮事件循环；延迟记录图标实际位置，排查「快捷键可用但看不到图标」。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.logStatusItemPlacement()
        }
    }

    private func logStatusItemPlacement() {
        guard let item = statusItem else { return }
        let name = item.autosaveName ?? "nil"
        let defaults = UserDefaults.standard
        let savedVisible = defaults.object(forKey: "NSStatusItem Visible \(name)").map { "\($0)" } ?? "nil"
        let savedPosition = defaults.object(forKey: "NSStatusItem Preferred Position \(name)").map { "\($0)" } ?? "nil"
        let window = item.button?.window
        let windowInfo = window.map {
            "frame=\(NSStringFromRect($0.frame)) occlusionVisible=\($0.occlusionState.contains(.visible)) screen=\($0.screen?.localizedName ?? "nil")"
        } ?? "window=nil"
        let screens = NSScreen.screens.map {
            "\($0.localizedName) frame=\(NSStringFromRect($0.frame)) safeTop=\($0.safeAreaInsets.top) topRight=\($0.auxiliaryTopRightArea.map(NSStringFromRect) ?? "nil")"
        }.joined(separator: "; ")
        DiagnosticLogger.info(
            .launch,
            "statusItem placement: isVisible=\(item.isVisible) autosave=\(name) savedVisible=\(savedVisible) savedPosition=\(savedPosition) image=\(item.button?.image != nil) \(windowInfo) screens=[\(screens)]"
        )
    }

    /// 自动更新会重启应用：用户正在用 PastePlus（截图、录屏、面板或贴图在屏幕上）时先不装。
    private var isBusyForAutomaticUpdate: Bool {
        screenshotController.phase != .idle
            || historyPanel?.isVisible == true
            || todoPanel?.isVisible == true
            || settingsPanel?.isVisible == true
            || collagePanel?.isVisible == true
            || menuBarDropdown?.isVisible == true
            || ScreenshotPinBoard.shared.hasPins
            || appState.isExportingCollection
    }

    @objc private func checkForUpdatesAction() {
        updateManager.checkForUpdates()
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            toggleMenuBarDropdown()
            return
        }
        switch event.type {
        case .rightMouseUp:
            showStatusItemContextMenu()
        default:
            toggleMenuBarDropdown()
        }
    }

    private func showStatusItemContextMenu() {
        guard let button = statusItem?.button,
              let menu = statusItemRightClickMenu,
              let event = NSApp.currentEvent else {
            return
        }
        NSMenu.popUpContextMenu(menu, with: event, for: button)
    }

    private func toggleMenuBarDropdown() {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        if menuBarDropdown?.isVisible == true {
            menuBarDropdown?.hide()
            pasteTargetApplication = nil
            return
        }
        pasteTargetApplication = frontmostExternalApplication()
        if todoPanel?.isPinned != true {
            todoPanel?.hide()
        }
        historyPanel?.hide(reason: "menuBar")
        menuBarDropdown?.show(relativeTo: statusItem?.button)
    }

    @objc private func showSettingsPanelAction() {
        showSettingsPanel()
    }

    private func showHistoryPanel() {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        if appState.settings.historyPanelStyle == .cursor {
            showCursorHistoryPanel()
            return
        }
        menuBarDropdown?.hide()
        guard PanelShortcutTogglePolicy.action(isVisible: historyPanel?.isVisible == true) == .show else {
            historyPanel?.hide(reason: "hotkey")
            pasteTargetApplication = nil
            return
        }
        let targetApplication = frontmostExternalApplication()
        pasteTargetApplication = targetApplication
        appState.prepareHistoryPresentation()
        if todoPanel?.isPinned != true {
            todoPanel?.hide()
        }
        // Keep the shortcut path independent of WindowServer window enumeration.
        // The drawer animation moves the already-rendered window on the pointer's screen.
        historyPanel?.show()
    }

    /// 跟随光标形态：历史快捷键在鼠标指针旁打开菜单栏同款面板，再按一次收起。
    private func showCursorHistoryPanel() {
        historyPanel?.hide(reason: "cursor")
        guard PanelShortcutTogglePolicy.action(isVisible: menuBarDropdown?.isVisible == true) == .show else {
            menuBarDropdown?.hide()
            pasteTargetApplication = nil
            return
        }
        pasteTargetApplication = frontmostExternalApplication()
        if todoPanel?.isPinned != true {
            todoPanel?.hide()
        }
        menuBarDropdown?.show(atCursor: NSEvent.mouseLocation)
    }

    /// 全局规则共用查询入口，粘贴前保留原目标应用。
    private func performQuickAction(_ binding: QuickActionBinding) {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        let targetApplication = binding.action == .paste ? frontmostExternalApplication() : nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let record = try await self.appState.quickActionRecord(binding)
                guard !self.screenshotController.blocksGlobalPanelActions,
                      !ShortcutRecordingState.shared.suppressesGlobalActions,
                      self.appState.settings.quickActions.contains(binding) else { return }
                guard let record else {
                    self.appState.permissionMessage = L(
                        "\(binding.source.title)历史中没有第 \(binding.position) 项记录。",
                        "No item #\(binding.position) found in \(binding.source.title) history."
                    )
                    NSSound.beep()
                    return
                }
                switch binding.action {
                case .paste:
                    if self.screenshotController.insertQuickPasteIntoTextDraft(record) {
                        return
                    }
                    self.menuBarDropdown?.hide()
                    self.historyPanel?.hide(reason: "quickAction")
                    self.paste(record, targetApplication: targetApplication, source: "quickAction")
                case .pin:
                    guard HistoryPinSupport.pin(record) else {
                        self.appState.permissionMessage = L(
                            "钉图失败：图片不可用，或贴图数量、内存预算已达上限。",
                            "Pin failed: image is unavailable, or the pin count or memory limit has been reached."
                        )
                        NSSound.beep()
                        return
                    }
                    self.menuBarDropdown?.hide()
                    self.historyPanel?.hide(reason: "quickAction")
                case .download:
                    let configuredPath = self.appState.settings.exportDirectoryPath
                    do {
                        let destination = try await Task.detached(priority: .userInitiated) {
                            try ClipboardRecordExport.save(record, configuredPath: configuredPath)
                        }.value
                        let folderName = destination.deletingLastPathComponent().lastPathComponent
                        self.appState.permissionMessage = L(
                            "已保存到「\(folderName)」：\(destination.lastPathComponent)",
                            "Saved to \(folderName): \(destination.lastPathComponent)"
                        )
                    } catch {
                        self.appState.permissionMessage = L(
                            "下载失败：\(error.localizedDescription)",
                            "Download failed: \(error.localizedDescription)"
                        )
                        NSSound.beep()
                    }
                }
            } catch {
                self.appState.persistenceMessage = L(
                    "读取快速操作记录失败：\(error.localizedDescription)",
                    "Failed to load quick action record: \(error.localizedDescription)"
                )
                NSSound.beep()
            }
        }
    }

    private func handleTodoHotKey() {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        let style = appState.settings.historyPanelStyle
        let isHistoryVisible = (style == .cursor ? menuBarDropdown?.isVisible == true : historyPanel?.isVisible == true)
        let action = TodoShortcutRoutingPolicy.action(
            openTodoInHistoryPanel: appState.settings.openTodoInHistoryPanel,
            historyTabs: appState.settings.historyTabs,
            historyPanelVisible: isHistoryVisible,
            currentHistoryTab: appState.currentResolvedHistoryTab
        )
        switch action {
        case .toggleStandaloneTodoPanel:
            showTodoPanel()
        case .showHistoryOnTodos:
            if style == .cursor {
                historyPanel?.hide(reason: "todo")
                pasteTargetApplication = frontmostExternalApplication()
                if todoPanel?.isPinned != true {
                    todoPanel?.hide()
                }
                menuBarDropdown?.show(atCursor: NSEvent.mouseLocation, targetTab: .todos)
            } else {
                menuBarDropdown?.hide()
                pasteTargetApplication = frontmostExternalApplication()
                if todoPanel?.isPinned != true {
                    todoPanel?.hide()
                }
                appState.prepareHistoryPresentation(selecting: .todos)
                historyPanel?.show()
            }
        case .switchVisibleHistoryToTodos:
            if style == .cursor {
                menuBarDropdown?.selectTab(.todos)
            } else {
                appState.requestHistoryTab(.todos)
            }
        case .hideHistoryPanel:
            if style == .cursor {
                menuBarDropdown?.hide()
                pasteTargetApplication = nil
            } else {
                historyPanel?.hide(reason: "todoHotkey")
                pasteTargetApplication = nil
            }
        }
    }

    private func showTodoPanel() {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        menuBarDropdown?.hide()
        guard PanelShortcutTogglePolicy.action(isVisible: todoPanel?.isVisible == true) == .show else {
            todoPanel?.hide()
            return
        }
        let targetScreen = workingScreen(for: frontmostExternalApplication())
        historyPanel?.hide(reason: "todo")
        todoPanel?.show(on: targetScreen)
    }

    /// 历史面板的尺寸由形态决定，贴靠边缘由用户配置决定。
    private var historyPanelPresentation: PanelPresentation {
        let base: PanelPresentation = appState.settings.historyPanelStyle == .clothesline
            ? .historyClothesline
            : .historyDefault
        return base.placed(at: appState.settings.historyPanelPlacement.edge)
    }

    private var todoPanelPresentation: PanelPresentation {
        PanelPresentation.todoDefault.placed(at: appState.settings.todoPanelPlacement.edge)
    }

    /// 贴靠边缘变化时只重新定位窗口，面板内容保持不动。
    private func applyPanelPlacementSettings() {
        historyPanel?.setPresentation(historyPanelPresentation)
        todoPanel?.setPresentation(todoPanelPresentation)
    }

    /// 历史面板内容装配。标准卡片栏与晾衣架共用同一个窗口，
    /// 形态切换只是换一份 contentView，窗口的层级、动画与自动隐藏逻辑保持不变。
    private func configureHistoryPanelContent() {
        let style = appState.settings.historyPanelStyle
        historyPanel?.setPresentation(historyPanelPresentation)

        let onPaste: (ClipboardRecord) -> Void = { [weak self] record in
            let target = self?.resolvedPasteTarget
            self?.historyPanel?.hide(reason: "paste")
            self?.paste(record, targetApplication: target, source: "history-\(style.rawValue)")
        }
        // 待办、二维码不在历史里，粘贴后不当作一次使用写回历史。
        let onPasteDerived: (ClipboardRecord) -> Void = { [weak self] record in
            let target = self?.resolvedPasteTarget
            self?.historyPanel?.hide(reason: "paste")
            self?.paste(record, targetApplication: target, source: "history-\(style.rawValue)-derived", marksUsed: false)
        }
        let onViewTodos: () -> Void = { [weak self] in self?.showTodoPanel() }
        let onOpenCollage: () -> Void = { [weak self] in self?.showCollagePanel() }
        // 历史面板是浮在最上层的抽屉，先收起再打开设置窗口，避免挡住设置。
        let onOpenSettings: () -> Void = { [weak self] in
            self?.historyPanel?.hide(reason: "settings")
            self?.showSettingsPanel()
        }
        let onClose: () -> Void = { [weak self] in self?.historyPanel?.hide(reason: "close") }
        let onAutoHideSuspensionChange: (Bool) -> Void = { [weak self] suspended in
            self?.historyPanel?.setAutoHideSuspended(suspended)
        }

        switch style {
        case .cards, .cursor:
            // 跟随光标形态不显示抽屉面板，这里只保留标准卡片内容作为占位。
            if style == .cursor {
                historyPanel?.hide(reason: "styleChanged")
            }
            historyPanel?.setContent(
                HistoryPanelView(
                    appState: appState,
                    onPaste: onPaste,
                    onPasteDerived: onPasteDerived,
                    onViewTodos: onViewTodos,
                    onOpenCollage: onOpenCollage,
                    onOpenSettings: onOpenSettings,
                    onClose: onClose,
                    onAutoHideSuspensionChange: onAutoHideSuspensionChange
                ),
                scrollsHorizontallyWithWheel: true
            )
        case .clothesline:
            // 透明面板的空白区域必须让点击穿透到下层应用，
            // 因此用带命中区域登记表的宿主视图装配。
            let regionStore = ClotheslineHitRegionStore()
            historyPanel?.setClickThroughContent(
                ClotheslineHistoryPanelView(
                    appState: appState,
                    onPaste: onPaste,
                    onPasteDerived: onPasteDerived,
                    onViewTodos: onViewTodos,
                    onOpenCollage: onOpenCollage,
                    onOpenSettings: onOpenSettings,
                    onClose: onClose,
                    onAutoHideSuspensionChange: onAutoHideSuspensionChange,
                    onResolveFallbackPasteTarget: { [weak self] in
                        self?.resolvedPasteTarget
                    },
                    onDragWindowStateChange: { [weak self] isDragging in
                        self?.historyPanel?.setMouseEventsEnabled(!isDragging)
                    },
                    onRegisterDragRecovery: { [weak self] recovery in
                        self?.historyPanel?.setDragRecovery {
                            recovery()
                            self?.historyPanel?.setMouseEventsEnabled(true)
                        }
                    },
                    hitRegionStore: regionStore
                ),
                regionStore: regionStore
            )
            // 面板隐藏或形态切换时，强制结束进行中的拖拽并复原界面。
            historyPanel?.setDragRecovery { [weak self] in
                self?.historyPanel?.setMouseEventsEnabled(true)
            }
        }
    }

    private func showSettingsPanel() {
        settingsPanel?.show()
    }

    /// 启动或切换形态后，等主线程空下来再把历史面板预先布局一遍，第一次打开就不卡。
    private func scheduleHistoryPanelPrewarm() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.historyPanel?.prewarm()
        }
    }

    private func showCollagePanel() {
        guard !screenshotController.blocksGlobalPanelActions else {
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        menuBarDropdown?.hide()
        guard PanelShortcutTogglePolicy.action(isVisible: collagePanel?.isVisible == true) == .show else {
            collagePanel?.hide()
            return
        }
        historyPanel?.hide(reason: "collage")
        collagePanel?.show()
    }

    private func startScreenshot(autoOpenOCR: Bool = false) {
        if screenshotController.blocksScreenshotStart {
            DiagnosticLogger.warn(
                .screenshot,
                "start blocked=recording ocr=\(autoOpenOCR) phase=\(screenshotController.phase)"
            )
            appState.permissionMessage = L("录制或导出中，请先结束当前任务。", "Recording or exporting in progress. Finish the current task first.")
            return
        }
        DiagnosticLogger.info(.screenshot, "start requested ocr=\(autoOpenOCR)")
        // Do not hide history / todo / settings / collage — capture includes open PastePlus UI
        // so users can screenshot their own panels.
        screenshotController.start(autoOpenOCR: autoOpenOCR)
    }

    private func frontmostExternalApplication() -> NSRunningApplication? {
        externalApplicationTracker.currentExternalApplication()
    }

    private func workingScreen(for application: NSRunningApplication?) -> NSScreen? {
        guard let application else {
            return nil
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]],
              let primaryTop = NSScreen.screens.first?.frame.maxY else {
            return nil
        }

        for window in windows {
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? Int,
                  ownerPID == Int(application.processIdentifier),
                  let layer = window[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let quartzFrame = CGRect(dictionaryRepresentation: boundsDictionary),
                  !quartzFrame.isEmpty else {
                continue
            }
            let appKitFrame = NSRect(
                x: quartzFrame.minX,
                y: primaryTop - quartzFrame.maxY,
                width: quartzFrame.width,
                height: quartzFrame.height
            )
            return NSScreen.screens
                .map { ($0, $0.frame.intersection(appKitFrame).area) }
                .filter { $0.1 > 0 }
                .max { $0.1 < $1.1 }?
                .0
        }
        return nil
    }

    private func applyAutoHideSetting() {
        historyPanel?.setAutoHide(appState.settings.autoHidePanels)
        todoPanel?.setAutoHide(appState.settings.autoHidePanels)
    }

    private func applyThemeSetting() {
        let theme = appState.settings.theme
        PanelThemeController.shared.apply(theme)
        historyPanel?.applyTheme(theme)
        todoPanel?.applyTheme(theme)
        settingsPanel?.applyTheme(theme)
        collagePanel?.applyTheme(theme)
        menuBarDropdown?.applyTheme(theme)
    }

    /// 粘贴目标：面板打开后用户切到过的外部应用优先。
    ///
    /// 晾衣架面板可以点穿，用户常常先点进下层应用定位光标再双击卡片，
    /// 这时目标应是刚点进的应用，而不是打开面板那一刻的前台应用。
    /// 没有切换过时两者相同。
    private var resolvedPasteTarget: NSRunningApplication? {
        externalApplicationTracker.currentExternalApplication()
            ?? pasteTargetApplication
    }

    private func paste(
        _ record: ClipboardRecord,
        targetApplication: NSRunningApplication? = nil,
        source: String,
        marksUsed: Bool = true
    ) {
        let target = targetApplication ?? resolvedPasteTarget
        PasteController.paste(record: record, targetApplication: target, source: source) { [weak self] result in
            guard let self else { return }
            if marksUsed {
                if case .writeFailed = result { } else { self.appState.markRecordUsed(record) }
            }
            switch result {
            case .pasted:
                SoundFeedbackManager.shared.play(.clipboardPaste)
            case .copiedNeedsPermission(let prompted):
                self.appState.permissionMessage = prompted
                    ? L(
                        "自动粘贴需要开启辅助功能权限。当前记录已复制到剪贴板。若你已经授权，请重新构建后的应用从辅助功能列表中移除再添加一次。",
                        "Auto-paste requires Accessibility permission. The item has been copied to the clipboard. If you already granted access, remove and re-add the app in Accessibility settings."
                    )
                    : L(
                        "当前记录已复制，但自动粘贴仍需要辅助功能权限。",
                        "Item copied, but auto-paste still requires Accessibility permission."
                    )
                if prompted {
                    self.showSettingsPanel()
                }
            case .writeFailed:
                self.appState.permissionMessage = L(
                    "无法粘贴：原始数据不可用，或文件已被移动或删除。",
                    "Cannot paste: original data is unavailable, or the file was moved or deleted."
                )
            case .copiedNoTarget:
                self.appState.permissionMessage = L(
                    "已复制，未找到仍在运行的目标应用，未自动粘贴。",
                    "Copied, but no running target app was found for auto-paste."
                )
            case .activationFailed:
                self.appState.permissionMessage = L(
                    "已复制，但目标应用未能在超时内激活，未发送粘贴快捷键。",
                    "Copied, but the target app did not activate in time to receive the paste shortcut."
                )
            }
        }
        pasteTargetApplication = nil
    }
}

private extension NSRect {
    var area: CGFloat {
        width * height
    }
}

#if PASTEPLUS_DEBUG_TOOLS
// MARK: - Control Plane Debug Entry Points

extension AppDelegate {
    struct DebugWindowSnapshot: Sendable {
        let key: String
        let windowNumber: Int
        let isVisible: Bool
        let level: Int
        let frame: NSRect
    }

    func debugShowHistoryPanel(on screen: NSScreen?, autoHide: Bool) {
        appState.prepareHistoryPresentation()
        historyPanel?.setAutoHideSuspended(!autoHide)
        historyPanel?.show(on: screen, animated: false)
    }

    func debugShowTodoPanel(on screen: NSScreen?, autoHide: Bool) {
        todoPanel?.setAutoHideSuspended(!autoHide)
        todoPanel?.show(on: screen, animated: false)
    }

    func debugShowSettingsPanel(on screen: NSScreen?, width: CGFloat? = nil, height: CGFloat? = nil) {
        if let width, let height {
            settingsPanel?.setWindowSize(NSSize(width: width, height: height))
        }
        settingsPanel?.show(on: screen, animated: false)
    }

    func debugShowCollagePanel(on screen: NSScreen?, width: CGFloat? = nil, height: CGFloat? = nil) {
        if let width, let height {
            collagePanel?.setWindowSize(NSSize(width: width, height: height))
        }
        collagePanel?.show(on: screen, animated: false)
    }

    func debugShowDropdown(at point: NSPoint, autoHide: Bool) {
        menuBarDropdown?.setAutoHideSuspended(!autoHide)
        menuBarDropdown?.show(atCursor: point)
    }

    func debugMovePanel(named name: String, origin: NSPoint) {
        switch name.lowercased() {
        case "history": historyPanel?.setFrameOrigin(origin)
        case "todo": todoPanel?.setFrameOrigin(origin)
        case "settings": settingsPanel?.setFrameOrigin(origin)
        case "collage": collagePanel?.setFrameOrigin(origin)
        default: break
        }
    }

    /// 收起面板时一并恢复自动隐藏，避免调试时的暂停状态残留到之后的手动操作。
    func debugHidePanel(named name: String) {
        let target = name.lowercased()
        let hidesAll = !["history", "todo", "settings", "collage", "dropdown"].contains(target)
        if hidesAll || target == "history" {
            historyPanel?.setAutoHideSuspended(false)
            historyPanel?.hide(animated: false, reason: "controlPlane")
        }
        if hidesAll || target == "todo" {
            todoPanel?.setAutoHideSuspended(false)
            todoPanel?.hide(animated: false, reason: "controlPlane")
        }
        if hidesAll || target == "settings" {
            settingsPanel?.hide(animated: false, reason: "controlPlane")
        }
        if hidesAll || target == "collage" {
            collagePanel?.hide(animated: false, reason: "controlPlane")
        }
        if hidesAll || target == "dropdown" {
            menuBarDropdown?.setAutoHideSuspended(false)
            menuBarDropdown?.hide(animated: false)
        }
    }

    func debugStartScreenshotDemo(on screen: NSScreen?, mode: String) async -> Bool {
        guard let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return false
        }
        return await screenshotController.startDemoSession(on: targetScreen, mode: mode)
    }

    func debugDismissScreenshotDemo() {
        screenshotController.cancel()
    }

    /// 用户正在进行真实截图/录屏（不是控制通道打开的演示会话）。此时遮罩窗口里是整屏画面，不允许自截图。
    var debugIsRealCaptureSessionActive: Bool {
        screenshotController.phase != .idle && !screenshotController.isDemoSessionActive
    }

    func debugWindowSnapshots(backdropWindowNumber: Int?, backdropFrame: NSRect?) -> [DebugWindowSnapshot] {
        var result: [DebugWindowSnapshot] = []
        if let bid = backdropWindowNumber, let frame = backdropFrame {
            result.append(DebugWindowSnapshot(key: "backdrop", windowNumber: bid, isVisible: true, level: NSWindow.Level.normal.rawValue, frame: frame))
        }
        let panels: [(String, FloatingPanelController?)] = [
            ("history", historyPanel),
            ("todo", todoPanel),
            ("settings", settingsPanel),
            ("collage", collagePanel)
        ]
        for (key, panel) in panels {
            guard let panel else { continue }
            result.append(DebugWindowSnapshot(key: key, windowNumber: panel.windowNumber, isVisible: panel.isVisible, level: panel.windowLevel, frame: panel.windowFrame))
        }
        if let p = menuBarDropdown {
            result.append(DebugWindowSnapshot(key: "dropdown", windowNumber: p.windowNumber, isVisible: p.isVisible, level: p.windowLevel, frame: p.windowFrame))
        }
        for (idx, pin) in ScreenshotPinBoard.shared.windowFrames.enumerated() {
            result.append(DebugWindowSnapshot(key: "pin-\(idx)", windowNumber: pin.windowNumber, isVisible: true, level: pin.level, frame: pin.frame))
        }
        for snap in screenshotController.debugWindowSnapshots() {
            result.append(DebugWindowSnapshot(key: snap.key, windowNumber: snap.windowNumber, isVisible: true, level: snap.level, frame: snap.frame))
        }
        return result
    }
}
#endif
