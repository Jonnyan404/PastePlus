import AppKit
import ApplicationServices
import PastePlusCore
import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPanelView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var updates: UpdateManager
    @ObservedObject private var theme = PanelThemeController.shared
    @ObservedObject private var backdropStore = PanelBackdropImageStore.shared
    @ObservedObject private var soundManager = SoundFeedbackManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var historyHotKey: HotKey = .historyDefault
    /// 快速操作草稿，选择项与快捷键整体保存。
    @State private var quickActions = QuickActionBinding.defaults
    /// 历史面板内的收藏快捷键草稿。
    @State private var favoriteHotKey: HotKey = .favoriteDefault
    @State private var todoHotKey: HotKey = .todoDefault
    @State private var collageHotKey: HotKey = .collageDefault
    @State private var screenshotHotKey: HotKey = .screenshotDefault
    @State private var ocrScreenshotHotKey: HotKey = .ocrScreenshotDefault
    @State private var pinHotKey: HotKey = .pinDefault
    @State private var copyHotKey: HotKey = .copyDefault
    @State private var screenshotSaveHotKey: HotKey = .screenshotSaveDefault
    @State private var screenshotLongCaptureHotKey: HotKey = .screenshotLongCaptureDefault
    @State private var screenshotOCRHotKey: HotKey = .screenshotOCRDefault
    @State private var screenshotRecordHotKey: HotKey = .screenshotRecordDefault
    @State private var screenshotColorPickerHotKey: HotKey = .screenshotColorPickerDefault
    @State private var previousScreenshotRegionHotKey: HotKey = .previousScreenshotRegionDefault
    @State private var nextScreenshotRegionHotKey: HotKey = .nextScreenshotRegionDefault
    @State private var selectedSection: SettingsSection = .general
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var screenCaptureGranted = CGPreflightScreenCaptureAccess()
    @State private var historyDraft = ClipboardHistoryLimits.default
    @State private var historyDraftError: String?
    @State private var historyRiskMessage: String?
    @State private var pendingHistoryLimits: ClipboardHistoryLimits?
    @State private var pendingHistoryPreview: HistoryCleanupPreview?
    @State private var showHistoryCleanupConfirmation = false
    @State private var historyCountText = ""
    @State private var historyTextItemText = ""
    @State private var historyTotalText = ""
    @State private var historyImageText = ""
    @State private var historyPixelsText = ""
    @State private var historyDiskText = ""
    @State private var historyRetentionText = ""
    @State private var clearHistoryMessage: String?
    @State private var clearHistorySucceeded = false
    @State private var isClearingHistory = false
    @State private var diagnosticsMessage: String?
    @State private var diagnosticsSucceeded = false
    @State private var isApplyingHotKeyAssignment = false
    @State private var microphoneDenied = false
    @State private var soundVolumeDraft: Double = SoundFeedbackSettings.defaultVolume
    @State private var isEditingSoundVolume = false

    var body: some View {
        let _ = theme.revision
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
            Rectangle()
                .fill(PanelDesign.hairline)
                .frame(width: 1)
            detail
        }
        .frame(minWidth: 648, minHeight: 420)
        .background(PanelBackdrop(level: .base))
        .foregroundStyle(PanelDesign.textPrimary)
        .appColorScheme()
        .onAppear {
            historyHotKey = appState.settings.historyHotKey
            quickActions = appState.settings.quickActions
            favoriteHotKey = appState.settings.favoriteHotKey
            todoHotKey = appState.settings.todoHotKey
            collageHotKey = appState.settings.collageHotKey
            screenshotHotKey = appState.settings.screenshotHotKey
            ocrScreenshotHotKey = appState.settings.ocrScreenshotHotKey
            pinHotKey = appState.settings.pinHotKey
            copyHotKey = appState.settings.copyHotKey
            screenshotSaveHotKey = appState.settings.screenshotSaveHotKey
            screenshotLongCaptureHotKey = appState.settings.screenshotLongCaptureHotKey
            screenshotOCRHotKey = appState.settings.screenshotOCRHotKey
            screenshotRecordHotKey = appState.settings.screenshotRecordHotKey
            screenshotColorPickerHotKey = appState.settings.screenshotColorPickerHotKey
            previousScreenshotRegionHotKey = appState.settings.previousScreenshotRegionHotKey
            nextScreenshotRegionHotKey = appState.settings.nextScreenshotRegionHotKey
            historyDraft = appState.settings.historyLimits
            if selectedSection == .general {
                soundManager.reloadCatalog()
            }
            soundVolumeDraft = appState.settings.soundFeedback.volume
            appState.refreshLaunchAtLoginStatus()
            refreshAccessibilityStatus()
            refreshScreenCaptureStatus()
        }
        .onDisappear {
            SoundFeedbackManager.shared.stopAudition()
            commitSoundVolumeIfNeeded()
        }
        .onChange(of: selectedSection) { oldSection, newSection in
            if oldSection == .general && newSection != .general {
                SoundFeedbackManager.shared.stopAudition()
                commitSoundVolumeIfNeeded()
            }
            if newSection == .general {
                soundManager.reloadCatalog()
                if !isEditingSoundVolume {
                    soundVolumeDraft = appState.settings.soundFeedback.volume
                }
            }
            if newSection == .permissions || newSection == .diagnostics {
                refreshAccessibilityStatus()
                refreshScreenCaptureStatus()
            }
            if newSection == .diagnostics {
                DiagnosticLogger.info(
                    .permission,
                    "status ax=\(accessibilityGranted) screen=\(screenCaptureGranted)"
                )
            }
        }
        .onChange(of: appState.settings.soundFeedback.volume) { _, newValue in
            if !isEditingSoundVolume {
                soundVolumeDraft = newValue
            }
        }
        .onChange(of: soundVolumeDraft) { _, newValue in
            if !isEditingSoundVolume, abs(appState.settings.soundFeedback.volume - newValue) > 0.0001 {
                appState.updateSettings {
                    $0.soundFeedback.volume = newValue
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appState.refreshLaunchAtLoginStatus()
            refreshAccessibilityStatus()
            refreshScreenCaptureStatus()
        }
        #if PASTEPLUS_DEBUG_TOOLS
        .onReceive(appState.debugUIControl.$settingsSection) { command in
            guard let command else { return }
            appState.debugUIControl.consumeSettingsSection(command)
            switch command.key.lowercased() {
            case "general": selectedSection = .general
            case "appearance", "theme": selectedSection = .appearance
            case "screenshot": selectedSection = .screenshot
            case "history", "storage": selectedSection = .history
            case "recording": selectedSection = .recording
            case "shortcuts", "hotkeys": selectedSection = .shortcuts
            case "permissions": selectedSection = .permissions
            case "diagnostics": selectedSection = .diagnostics
            default: break
            }
        }
        .debugAutomationIdentifier(AccessibilityIdentifiers.settingsPanel)
        #endif
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                sidebarBrandIcon
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 18, height: 18)
                    .foregroundStyle(PanelDesign.accent)
                    .accessibilityHidden(true)
                Text("PastePlus")
                    .font(PanelDesign.brandFont)
                    .foregroundStyle(PanelDesign.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                    .allowsTightening(true)
                    .layoutPriority(1)
            }
                .padding(.horizontal, 14)
                .padding(.top, 18)

            VStack(spacing: 4) {
                ForEach(SettingsSection.allCases) { section in
                    let isSelected = selectedSection == section
                    Button {
                        withAnimation(reduceMotion ? nil : PanelDesign.selectionAnimation) {
                            selectedSection = section
                        }
                    } label: {
                        HStack(spacing: 10) {
                            AppIcon(
                                systemName: section.systemImage,
                                size: .md,
                                style: isSelected
                                    ? .solid(fill: section.accentColor, foreground: .white)
                                    : .plain
                            )
                            Text(section.title)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                            Spacer()
                        }
                        .foregroundStyle(isSelected ? PanelDesign.textPrimary : PanelDesign.textMuted)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                        .background(isSelected ? PanelDesign.selectedFill : Color.clear)
                        .clipShape(PanelChromeShape(role: .control, corner: 8))
                        .overlay(
                            PanelChromeBorder(
                                role: .control,
                                color: isSelected ? PanelDesign.accent.opacity(0.40) : Color.clear,
                                calibrationColor: PanelDesign.accentSecondary,
                                corner: 8
                            )
                        )
                        .overlay(alignment: .leading) {
                            PanelChromeShape(role: .capsule)
                                .fill(PanelDesign.selectionAccentStyle)
                                .frame(width: PanelDesign.accentBarWidth, height: 18)
                                .offset(x: 4)
                                .opacity(isSelected ? 1 : 0)
                        }
                        .panelHoverSurface(cornerRadius: 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 8)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("联系作者", "Contact"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PanelDesign.textMuted)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                SettingsCopyableLabel(
                    value: FeedbackMailPolicy.recipient,
                    accessibilityName: L("反馈邮箱", "Feedback Email")
                )
                // Packaged app version from Info.plist (CFBundleShortVersionString + CFBundleVersion).
                SettingsCopyableLabel(
                    value: Self.packagedVersionLabel,
                    accessibilityName: L("版本", "Version")
                )
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
        .background(PanelBackdrop(level: .sidebar))
    }

    /// 使用与状态栏相同的品牌模板；资源缺失时保留可见的系统图标。
    private var sidebarBrandIcon: Image {
        if let image = PastePlusBrandAssets.menuBarTemplateImage {
            return Image(nsImage: image)
        }
        return Image(appSymbol: MenuBarPresentation.default.symbolName)
    }

    private static var changelogURL: URL {
        AppLinks.changelogURL
    }

    /// 从当前 App Bundle 的 Info.plist 读取 Marketing Version 和 Build Number。
    private static var packagedVersionLabel: String {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short?.trimmingCharacters(in: .whitespacesAndNewlines),
                build?.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case let (version?, build?) where !version.isEmpty && !build.isEmpty:
            return "v\(version) (\(build))"
        case let (version?, _) where !version.isEmpty:
            return "v\(version)"
        case let (_, build?) where !build.isEmpty:
            return "build \(build)"
        default:
            // Unpackaged `swift run` / debug without Info.plist keys.
            return L("开发构建", "Dev Build")
        }
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedSection.title)
                        .font(PanelDesign.pageTitleFont)
                        .foregroundStyle(PanelDesign.textPrimary)
                    Text(selectedSection.subtitle)
                        .font(PanelDesign.captionFont)
                        .foregroundStyle(PanelDesign.textMuted)
                }
                .padding(.top, 24)
                .padding(.bottom, 2)

                if let persistenceMessage = appState.persistenceMessage {
                    Label(persistenceMessage, appSymbol: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PanelDesign.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PanelDesign.warning.opacity(0.12))
                        .clipShape(PanelChromeShape(role: .control, corner: 8))
                }

                Group {
                    switch selectedSection {
                    case .general:
                        generalSettings
                    case .appearance:
                        appearanceSettings
                    case .screenshot:
                        screenshotSettings
                    case .history:
                        historyStorageSettings
                    case .recording:
                        recordingSettings
                    case .shortcuts:
                        shortcutSettings
                    case .permissions:
                        permissionSettings
                    case .diagnostics:
                        diagnosticsSettings
                    }
                }
                .id(selectedSection)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var generalSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(title: L("基本", "General")) {
                SettingsRow(title: L("语言", "Language")) {
                    SettingsSegmentedPicker(
                        selection: languageBinding,
                        options: AppLanguage.allCases.map {
                            .init(value: $0, title: $0.compactDisplayName)
                        }
                    )
                }

                SettingsDivider()

                SettingsRow(title: L("暂停监听剪贴板", "Pause Clipboard Monitoring")) {
                    SettingsToggle(isOn: pausedBinding)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("开机自启动", "Launch at Login"),
                    detail: launchAtLoginDetail,
                    isEnabled: appState.launchAtLoginStatus.canToggle
                ) {
                    SettingsToggle(isOn: launchAtLoginBinding)
                        .disabled(!appState.launchAtLoginStatus.canToggle)
                }

                SettingsDivider()

                SettingsRow(title: L("点击外部自动隐藏", "Auto-Hide on Click Outside")) {
                    SettingsToggle(isOn: autoHideBinding)
                }
            }

            SettingsGroup(title: L("面板布局", "Panel Layout")) {
                SettingsRow(title: L("历史面板形态", "History Panel Style"), help: historyPanelStyleHelp) {
                    SettingsSegmentedPicker(
                        selection: historyPanelStyleBinding,
                        options: HistoryPanelStyle.allCases.map {
                            .init(value: $0, title: historyPanelStyleTitle($0))
                        }
                    )
                }

                SettingsDivider()

                SettingsRow(
                    title: L("历史面板位置", "History Panel Position"),
                    detail: appState.settings.historyPanelStyle == .cursor
                        ? L("跟随光标时不生效", "Not used in Cursor mode")
                        : nil,
                    isEnabled: appState.settings.historyPanelStyle != .cursor
                ) {
                    SettingsSegmentedPicker(
                        selection: historyPanelPlacementBinding,
                        options: [
                            .init(value: .bottom, title: L("底部", "Bottom"), systemImage: "rectangle.bottomthird.inset.filled"),
                            .init(value: .top, title: L("顶部", "Top"), systemImage: "rectangle.topthird.inset.filled")
                        ]
                    )
                    .disabled(appState.settings.historyPanelStyle == .cursor)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("待办面板位置", "Todo Panel Position"),
                    detail: appState.settings.openTodoInHistoryPanel
                        ? L("待办快捷键当前在历史面板中打开；独立待办面板仍按此位置停靠。", "Todos shortcut currently opens in History; standalone Todo panel still docks here.")
                        : nil
                ) {
                    SettingsSegmentedPicker(
                        selection: todoPanelPlacementBinding,
                        options: [
                            .init(value: .left, title: L("左侧", "Left"), systemImage: "rectangle.leftthird.inset.filled"),
                            .init(value: .right, title: L("右侧", "Right"), systemImage: "rectangle.rightthird.inset.filled")
                        ]
                    )
                }
            }

            HistoryTabsSettingsView(appState: appState)

            soundFeedbackSettingsGroup

            SettingsGroup(title: L("文件保存", "File Saving")) {
                SettingsRow(
                    title: L("图片与下载位置", "Images & Downloads"),
                    detail: exportDirectoryDetail,
                    help: L("用于截图保存、钉图保存、历史下载、拼图与二维码导出", "Used for screenshots, pinned images, downloads, collages, and QR exports")
                ) {
                    HStack(spacing: 8) {
                        if !appState.settings.exportDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(L("恢复默认", "Reset")) {
                                appState.updateSettings {
                                    $0.exportDirectoryPath = ""
                                }
                            }
                            .buttonStyle(CapsuleActionButtonStyle())
                        }
                        Button {
                            chooseExportDirectory()
                        } label: {
                            Label(L("选择…", "Choose…"), appSymbol: "folder")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: L("Markdown 导出位置", "Markdown Export Location"),
                    detail: markdownExportDirectoryDetail,
                    help: L("用于收藏夹导出为 Markdown 目录（含文本与图片资源）", "Used when exporting collections as Markdown folders with images")
                ) {
                    HStack(spacing: 8) {
                        if !appState.settings.markdownExportDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(L("恢复默认", "Reset")) {
                                appState.updateSettings {
                                    $0.markdownExportDirectoryPath = ""
                                }
                            }
                            .buttonStyle(CapsuleActionButtonStyle())
                        }
                        Button {
                            chooseMarkdownExportDirectory()
                        } label: {
                            Label(L("选择…", "Choose…"), appSymbol: "folder")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }

                SettingsDivider()

                SettingsRow(title: L("录屏保存位置", "Recording Save Location"), detail: recordPathDetail) {
                    HStack(spacing: 8) {
                        if !appState.settings.screenRecordSettings.outputDirectoryPath.isEmpty {
                            Button(L("恢复默认", "Reset")) {
                                appState.updateSettings {
                                    $0.screenRecordSettings.outputDirectoryPath = ""
                                }
                            }
                            .buttonStyle(CapsuleActionButtonStyle())
                        }
                        Button {
                            chooseRecordOutputDirectory()
                        } label: {
                            Label(L("选择…", "Choose…"), appSymbol: "folder")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }

                SettingsDivider()

                SettingsRow(title: L("录屏每次询问保存位置", "Always Ask for Recordings")) {
                    SettingsToggle(isOn: recordAskPathBinding)
                }
            }

            SettingsGroup(title: L("更新", "Updates")) {
                SettingsRow(title: L("软件更新", "Software Update"), detail: updateStatusDetail) {
                    Button {
                        updates.checkForUpdates()
                    } label: {
                        if updates.pendingInstallVersion != nil {
                            Label(L("立即安装", "Install Now"), appSymbol: "square.and.arrow.down")
                        } else {
                            Label(L("检查更新", "Check Now"), appSymbol: "arrow.clockwise")
                        }
                    }
                    .buttonStyle(CapsuleActionButtonStyle(
                        isProminent: updates.availableVersion != nil || updates.pendingInstallVersion != nil
                    ))
                    .disabled(!updates.isConfigured)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("自动检查更新", "Check Automatically"),
                    help: L("每小时检查一次，有新版本时通知。", "Checks hourly and notifies on new versions."),
                    isEnabled: updates.isConfigured
                ) {
                    SettingsToggle(isOn: Binding(
                        get: { updates.automaticallyChecks },
                        set: { updates.setAutomaticallyChecks($0) }
                    ))
                    .disabled(!updates.isConfigured)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("自动下载并安装", "Auto-Install Updates"),
                    help: L("后台下载，空闲时自动安装并重启。", "Downloads in background and installs when idle."),
                    isEnabled: updates.isConfigured && updates.automaticallyChecks
                ) {
                    SettingsToggle(isOn: Binding(
                        get: { updates.automaticallyInstalls },
                        set: { updates.setAutomaticallyInstalls($0) }
                    ))
                    .disabled(!updates.isConfigured || !updates.automaticallyChecks)
                }

                SettingsDivider()

                SettingsRow(title: L("更新记录", "Changelog")) {
                    Button {
                        NSWorkspace.shared.open(Self.changelogURL)
                    } label: {
                        Label(L("查看", "View"), appSymbol: "arrow.up.right")
                    }
                    .buttonStyle(CapsuleActionButtonStyle())
                    .help(Self.changelogURL.absoluteString)
                }
            }
        }
    }

    private var updateStatusDetail: String {
        guard updates.isConfigured else { return L("当前构建未启用更新", "Updates unavailable in this build") }
        if let version = updates.pendingInstallVersion {
            return L("v\(version) 已就绪，空闲时自动安装", "v\(version) ready; installs when idle")
        }
        if let version = updates.downloadingVersion {
            return L("正在后台下载 v\(version)…", "Downloading v\(version)…")
        }
        if let version = updates.availableVersion {
            return L("发现新版本 v\(version)", "v\(version) available")
        }
        guard let date = updates.lastCheckDate else { return L("尚未检查更新", "Not checked yet") }
        let formatted = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLocalization.locale))
        return L("上次检查：\(formatted)", "Last checked: \(formatted)")
    }

    /// 仅在需要用户处理或更新失败时解释开机自启动状态。
    private var launchAtLoginDetail: String? {
        if let message = appState.launchAtLoginMessage {
            return message
        }
        guard appState.launchAtLoginStatus == .requiresApproval else { return nil }
        return appState.launchAtLoginStatus.settingsDetail
    }

    private var soundFeedbackSettingsGroup: some View {
        let soundSettings = appState.settings.soundFeedback
        let catalog = soundManager.catalog
        return SettingsGroup(
            title: L("操作音效", "Sound Feedback"),
            help: L(
                "默认关闭，仅在关键结果完成时播放轻柔系统提示音；录屏期间自动静音。",
                "Off by default. Plays subtle system sounds only when key actions finish; muted during screen recording."
            )
        ) {
            SettingsRow(title: L("启用操作音效", "Enable Sound Feedback")) {
                SettingsToggle(isOn: soundFeedbackEnabledBinding)
            }

            SettingsDivider()

            SettingsRow(title: L("音量", "Volume")) {
                HStack(spacing: 8) {
                    Slider(
                        value: $soundVolumeDraft,
                        in: 0...1,
                        onEditingChanged: { editing in
                            isEditingSoundVolume = editing
                            if !editing {
                                commitSoundVolumeIfNeeded()
                            }
                        }
                    )
                    .frame(width: 170)
                    .accessibilityLabel(L("音量", "Volume"))
                    .accessibilityValue("\(Int((soundVolumeDraft * 100).rounded()))%")

                    Text("\(Int((soundVolumeDraft * 100).rounded()))%")
                        .font(PanelDesign.captionFont.monospacedDigit())
                        .foregroundStyle(PanelDesign.textMuted)
                        .frame(width: 36, alignment: .trailing)
                }
            }

            ForEach(SoundFeedbackEvent.allCases) { event in
                let currentChoice = soundSettings.choice(for: event)
                SettingsDivider()
                SettingsRow(title: event.title) {
                    HStack(spacing: 8) {
                        Picker("", selection: soundChoiceBinding(for: event)) {
                            Text(L("无（静音）", "None (Silent)"))
                                .tag(SoundChoice.none)

                            if !catalog.contains(currentChoice) {
                                Divider()
                                Text(fallbackSoundChoiceTitle(currentChoice, catalog: catalog))
                                    .tag(currentChoice)
                            }

                            if !catalog.coreAudioSounds.isEmpty || !catalog.systemSounds.isEmpty {
                                Section(L("系统内置", "Built-in System")) {
                                    ForEach(catalog.coreAudioSounds, id: \.fileName) { entry in
                                        Text(entry.displayName)
                                            .tag(entry.choice)
                                    }
                                    ForEach(catalog.systemSounds, id: \.self) { name in
                                        Text(name)
                                            .tag(SoundChoice.system(name: name))
                                    }
                                }
                            }

                            if !catalog.userSounds.isEmpty {
                                Section(L("用户音效", "User Sounds")) {
                                    ForEach(catalog.userSounds, id: \.self) { fileName in
                                        Text(catalog.displayName(forUserSound: fileName))
                                            .tag(SoundChoice.userSound(fileName: fileName))
                                    }
                                }
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 190)

                        Button {
                            SoundFeedbackManager.shared.audition(
                                currentChoice,
                                volume: soundVolumeDraft,
                                fallbackEvent: event
                            )
                        } label: {
                            Image(appSymbol: "speaker.wave.2", pointSize: 12)
                        }
                        .buttonStyle(IconOnlyButtonStyle())
                        .disabled(currentChoice == .none || soundVolumeDraft <= 0.001)
                        .help(L("试听当前音效", "Preview Sound"))
                        .accessibilityLabel(L("试听 \(event.title)", "Preview \(event.title)"))
                    }
                }
            }

            SettingsDivider()

            HStack(alignment: .center, spacing: 12) {
                Text(
                    L(
                        "将 .aiff / .wav / .caf / .m4a / .mp3 放入 ~/Library/Sounds/，重开设置即可选用。",
                        "Place .aiff, .wav, .caf, .m4a, or .mp3 files in ~/Library/Sounds/ and reopen Settings to use them."
                    )
                )
                .font(PanelDesign.captionFont)
                .foregroundStyle(PanelDesign.textMuted)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Button(L("恢复默认音色", "Reset Defaults")) {
                    soundVolumeDraft = SoundFeedbackSettings.defaultVolume
                    appState.updateSettings {
                        $0.soundFeedback.volume = SoundFeedbackSettings.defaultVolume
                        $0.soundFeedback.eventSounds = SoundFeedbackSettings.defaultEventSounds()
                    }
                }
                .buttonStyle(CapsuleActionButtonStyle())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func commitSoundVolumeIfNeeded() {
        isEditingSoundVolume = false
        let committed = soundVolumeDraft
        guard abs(appState.settings.soundFeedback.volume - committed) > 0.0001 else { return }
        appState.updateSettings {
            $0.soundFeedback.volume = committed
        }
    }

    private var soundFeedbackEnabledBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.soundFeedback.isEnabled },
            set: { enabled in
                appState.updateSettings { $0.soundFeedback.isEnabled = enabled }
            }
        )
    }

    private func soundChoiceBinding(for event: SoundFeedbackEvent) -> Binding<SoundChoice> {
        Binding(
            get: { appState.settings.soundFeedback.choice(for: event) },
            set: { newChoice in
                appState.updateSettings {
                    $0.soundFeedback.setChoice(newChoice, for: event)
                }
            }
        )
    }

    private func fallbackSoundChoiceTitle(_ choice: SoundChoice, catalog: SoundFeedbackCatalog) -> String {
        switch choice {
        case .none:
            return L("无（静音）", "None (Silent)")
        case let .system(name):
            return L("\(name)（不可用）", "\(name) (Unavailable)")
        case let .coreAudioSystem(fileName):
            let base = SoundFeedbackCatalogSpec.coreAudioEntry(for: fileName)?.displayName ?? fileName
            return L("\(base)（不可用）", "\(base) (Unavailable)")
        case let .userSound(fileName):
            let base = catalog.displayName(forUserSound: fileName)
            return L("\(base)（不可用）", "\(base) (Unavailable)")
        }
    }

    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsThemePicker(selection: themeBinding)

            // 只有半透明主题才有这一项，值按主题分别保存，说明放在问号气泡里。
            if PanelTheme.current.supportsTranslucency {
                SettingsGroup {
                    SettingsRow(
                        title: L("不透明度", "Opacity"),
                        help: L("背景太透时往右调实，仅影响「\(PanelTheme.current.name)」。", "Increase opacity for contrast. Applies only to \"\(PanelTheme.current.name)\".")
                    ) {
                        HStack(spacing: 8) {
                            Slider(value: surfaceSolidityBinding, in: 0...1)
                                .frame(width: 200)
                                .accessibilityLabel(L("不透明度", "Opacity"))
                                .accessibilityValue(surfaceSolidityDetail)
                            Button {
                                appState.updateSettings { $0.surfaceSolidity = 0 }
                            } label: {
                                Image(appSymbol: "arrow.counterclockwise", pointSize: 11)
                            }
                            .buttonStyle(IconOnlyButtonStyle())
                            .disabled(appState.settings.surfaceSolidity == 0)
                            .help(L("恢复主题原样", "Reset"))
                            .accessibilityLabel(L("恢复主题原样", "Reset"))
                        }
                    }
                }
            }

            panelBackdropSettingsGroup
        }
    }

    private var panelBackdropSettingsGroup: some View {
        let backdrop = appState.settings.panelBackdrop
        return SettingsGroup(
            title: L("面板背景图", "Panel Backdrop"),
            help: L(
                "晾衣架仅在卡片和工具条内显示，间隙保持透明；标准卡片栏铺在底板；跟随光标不启用。",
                "Clothesline shows slices inside cards and toolbar with transparent gaps; Cards fills the panel; excluded in Cursor mode."
            )
        ) {
            SettingsRow(
                title: L("启用背景图", "Enable Backdrop"),
                help: L(
                    "选图后会自动保存副本，原图移动或删除不影响使用。",
                    "A local copy is kept, so moving or deleting the original file won't break it."
                )
            ) {
                SettingsToggle(isOn: backdropEnabledBinding)
            }

            SettingsDivider()

            SettingsRow(
                title: L("背景图片", "Backdrop Image"),
                detail: panelBackdropImageDetail
            ) {
                HStack(spacing: 8) {
                    Button {
                        chooseBackdropImage()
                    } label: {
                        Label(
                            backdrop.hasImage ? L("更换图片", "Replace") : L("选择图片", "Choose Image"),
                            appSymbol: "photo"
                        )
                    }
                    .buttonStyle(CapsuleActionButtonStyle(isProminent: !backdrop.hasImage))

                    if backdrop.hasImage {
                        Button {
                            let cleared = backdropStore.removeImage(currentSettings: appState.settings.panelBackdrop)
                            appState.updateSettings { $0.panelBackdrop = cleared }
                        } label: {
                            Text(L("清除", "Clear"))
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }
            }

            if backdrop.hasImage {
                SettingsDivider()

                PanelBackdropSettingsPreviewBar(
                    backdropStore: backdropStore,
                    settings: backdrop,
                    reduceTransparency: reduceTransparency
                )
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsDivider()

                SettingsRow(
                    title: L("显影度", "Intensity"),
                    help: L("控制背景图在卡片上的清晰程度。", "Controls how strongly the backdrop shows through.")
                ) {
                    HStack(spacing: 8) {
                        Slider(value: backdropIntensityBinding, in: PanelBackdropPolicy.intensityRange)
                            .frame(width: 180)
                            .accessibilityLabel(L("显影度", "Intensity"))
                            .accessibilityValue("\(Int((backdrop.imageIntensity * 100).rounded()))%")
                        Text("\(Int((backdrop.imageIntensity * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PanelDesign.textMuted)
                            .frame(width: 36, alignment: .trailing)
                        Button {
                            appState.updateSettings { $0.panelBackdrop.imageIntensity = PanelBackdropSettings.default.imageIntensity }
                        } label: {
                            Image(appSymbol: "arrow.counterclockwise", pointSize: 11)
                        }
                        .buttonStyle(IconOnlyButtonStyle())
                        .disabled(abs(backdrop.imageIntensity - PanelBackdropSettings.default.imageIntensity) < 0.005)
                        .help(L("恢复默认显影度", "Reset intensity"))
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: L("垂直位置", "Vertical Position"),
                    help: L("图片较高时可上下调整截取区域。", "Pan vertically when cropping tall images.")
                ) {
                    HStack(spacing: 8) {
                        Slider(value: backdropVerticalPositionBinding, in: PanelBackdropPolicy.verticalPositionRange)
                            .frame(width: 180)
                            .accessibilityLabel(L("垂直位置", "Vertical Position"))
                            .accessibilityValue("\(Int((backdrop.verticalPosition * 100).rounded()))%")
                        Text("\(Int((backdrop.verticalPosition * 100).rounded()))%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PanelDesign.textMuted)
                            .frame(width: 36, alignment: .trailing)
                        Button {
                            appState.updateSettings { $0.panelBackdrop.verticalPosition = PanelBackdropSettings.default.verticalPosition }
                        } label: {
                            Image(appSymbol: "arrow.counterclockwise", pointSize: 11)
                        }
                        .buttonStyle(IconOnlyButtonStyle())
                        .disabled(abs(backdrop.verticalPosition - PanelBackdropSettings.default.verticalPosition) < 0.005)
                        .help(L("恢复垂直居中", "Reset to center"))
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: L("模糊", "Blur"),
                    help: L("轻度模糊背景，让文字更清晰。", "Softens the backdrop for readability.")
                ) {
                    HStack(spacing: 8) {
                        Slider(value: backdropBlurRadiusBinding, in: PanelBackdropPolicy.blurRadiusRange)
                            .frame(width: 180)
                            .accessibilityLabel(L("模糊", "Blur"))
                            .accessibilityValue("\(Int(backdrop.blurRadius.rounded())) pt")
                        Text("\(Int(backdrop.blurRadius.rounded())) pt")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PanelDesign.textMuted)
                            .frame(width: 36, alignment: .trailing)
                        Button {
                            appState.updateSettings { $0.panelBackdrop.blurRadius = 0 }
                        } label: {
                            Image(appSymbol: "arrow.counterclockwise", pointSize: 11)
                        }
                        .buttonStyle(IconOnlyButtonStyle())
                        .disabled(backdrop.blurRadius < 0.05)
                        .help(L("关闭模糊", "Reset blur"))
                    }
                }
            }

            if let errorMessage = backdropStore.lastErrorMessage {
                SettingsDivider()
                HStack(spacing: 6) {
                    Image(appSymbol: "exclamationmark.triangle.fill", pointSize: 11)
                        .foregroundStyle(PanelDesign.danger)
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(PanelDesign.danger)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            if reduceTransparency && backdrop.isActive {
                SettingsDivider()
                HStack(spacing: 6) {
                    Image(appSymbol: "eye.slash", pointSize: 11)
                        .foregroundStyle(PanelDesign.warning)
                    Text(L("已开启系统「减弱透明度」，背景图已暂停。", "Paused while Reduce Transparency is on."))
                        .font(.system(size: 11))
                        .foregroundStyle(PanelDesign.warning)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var panelBackdropImageDetail: String {
        guard appState.settings.panelBackdrop.hasImage else {
            return L("支持 PNG / JPG / WebP / HEIC", "PNG, JPG, WebP, or HEIC")
        }
        if let size = backdropStore.sourcePixelSize, size.width > 0, size.height > 0 {
            return "\(Int(size.width)) × \(Int(size.height)) px"
        }
        return L("已设置", "Selected")
    }

    private var backdropEnabledBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.panelBackdrop.enabled },
            set: { next in
                if next && !appState.settings.panelBackdrop.hasImage {
                    chooseBackdropImage()
                    return
                }
                guard next != appState.settings.panelBackdrop.enabled else { return }
                appState.updateSettings { $0.panelBackdrop.enabled = next }
            }
        )
    }

    private var backdropIntensityBinding: Binding<Double> {
        Binding(
            get: { appState.settings.panelBackdrop.imageIntensity },
            set: { value in
                let stepped = (PanelBackdropPolicy.clampedIntensity(value) * 20).rounded() / 20
                guard abs(stepped - appState.settings.panelBackdrop.imageIntensity) >= 0.001 else { return }
                appState.updateSettings { $0.panelBackdrop.imageIntensity = stepped }
            }
        )
    }

    private var backdropVerticalPositionBinding: Binding<Double> {
        Binding(
            get: { appState.settings.panelBackdrop.verticalPosition },
            set: { value in
                let stepped = (PanelBackdropPolicy.clampedVerticalPosition(value) * 50).rounded() / 50
                guard abs(stepped - appState.settings.panelBackdrop.verticalPosition) >= 0.001 else { return }
                appState.updateSettings { $0.panelBackdrop.verticalPosition = stepped }
            }
        )
    }

    private var backdropBlurRadiusBinding: Binding<Double> {
        Binding(
            get: { appState.settings.panelBackdrop.blurRadius },
            set: { value in
                let stepped = PanelBackdropPolicy.clampedBlurRadius(value).rounded()
                guard abs(stepped - appState.settings.panelBackdrop.blurRadius) >= 0.05 else { return }
                appState.updateSettings { $0.panelBackdrop.blurRadius = stepped }
            }
        )
    }

    private func chooseBackdropImage() {
        let panel = NSOpenPanel()
        panel.title = L("选择面板背景图片", "Choose Panel Backdrop Image")
        panel.prompt = L("设为背景", "Use as Backdrop")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .heic, .image]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if let updated = backdropStore.importImage(
                    from: url,
                    currentSettings: appState.settings.panelBackdrop
                ) {
                    appState.updateSettings { $0.panelBackdrop = updated }
                }
            }
        }
    }

    private var surfaceSolidityBinding: Binding<Double> {
        Binding(
            get: { appState.settings.surfaceSolidity },
            set: { value in
                // 滑动时按 5% 一档取整，避免每个像素都写一次设置。
                let stepped = (value * 20).rounded() / 20
                guard stepped != appState.settings.surfaceSolidity else { return }
                appState.updateSettings { $0.surfaceSolidity = stepped }
            }
        )
    }

    private var surfaceSolidityDetail: String {
        let value = appState.settings.surfaceSolidity
        return value == 0 ? L("主题原样", "Theme Default") : L("调实 \(Int((value * 100).rounded()))%", "Opacity +\(Int((value * 100).rounded()))%")
    }

    private var screenshotSettings: some View {
        let elementSnapDelayMs = ScreenshotStyle.clampedElementSnapDelayMilliseconds(
            appState.settings.screenshotStyle.elementSnapDelayMilliseconds
        )
        return VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(
                title: L("输出样式", "Output Style"),
                help: L("用于复制和导出截图；贴图仅保留圆角，不保留间距。", "Applies when copying or exporting; pins keep corner radius without padding.")
            ) {
                SettingsRow(title: L("截图圆角", "Corner Radius")) {
                    SettingsNumericControl(value: screenshotCornerBinding, range: 0...200, unit: "pt")
                }

                SettingsDivider()

                SettingsRow(title: L("截图间距", "Padding")) {
                    SettingsNumericControl(value: screenshotPaddingBinding, range: 0...120, unit: "pt")
                }

                SettingsDivider()

                SettingsRow(
                    title: L("截图阴影", "Shadow"),
                    help: L("随间距缩放；间距为 0 时不显示。", "Scales with padding; hidden at 0 pt.")
                ) {
                    SettingsToggle(isOn: screenshotShadowBinding)
                }
            }

            SettingsGroup(title: L("选区与吸附", "Selection & Snapping")) {
                SettingsRow(
                    title: L("元素吸附延迟", "Element Snap Delay"),
                    help: L("鼠标停留多久后吸附到界面元素；0 ms 为即时吸附，调大需停留更久（默认 0 ms）。", "How long the pointer pauses before snapping to UI elements. 0 ms snaps immediately; higher waits longer (default 0 ms).")
                ) {
                    HStack(spacing: 8) {
                        Slider(
                            value: screenshotElementSnapDelayBinding,
                            in: Double(ScreenshotStyle.elementSnapDelayRange.lowerBound)...Double(ScreenshotStyle.elementSnapDelayRange.upperBound),
                            step: Double(ScreenshotStyle.elementSnapDelayStep)
                        )
                        .frame(width: 180)
                        .accessibilityLabel(L("元素吸附延迟", "Element Snap Delay"))
                        .accessibilityValue("\(elementSnapDelayMs) ms")

                        Text("\(elementSnapDelayMs) ms")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PanelDesign.textMuted)
                            .frame(width: 48, alignment: .trailing)

                        Button {
                            appState.updateSettings {
                                $0.screenshotStyle.elementSnapDelayMilliseconds = ScreenshotStyle.defaultElementSnapDelayMilliseconds
                            }
                        } label: {
                            Image(appSymbol: "arrow.counterclockwise", pointSize: 11)
                        }
                        .buttonStyle(IconOnlyButtonStyle())
                        .disabled(elementSnapDelayMs == ScreenshotStyle.defaultElementSnapDelayMilliseconds)
                        .help(L("恢复默认延迟", "Reset delay"))
                    }
                }
            }

            SettingsGroup(title: L("标注与记忆", "Annotations & Memory")) {
                SettingsRow(title: L("记住上次工具", "Remember Last Tool")) {
                    SettingsToggle(isOn: screenshotRememberToolBinding)
                }

                if !appState.settings.screenshotStyle.rememberLastAnnotationTool {
                    SettingsDivider()

                    SettingsRow(title: L("默认标注工具", "Default Tool")) {
                        Picker(L("默认标注工具", "Default Tool"), selection: screenshotDefaultToolBinding) {
                            ForEach(ScreenshotAnnotationKind.allCases, id: \.self) { kind in
                                Text(kind.displayName).tag(kind)
                            }
                        }
                        .settingsMenuPicker()
                    }
                }

                SettingsDivider()

                SettingsRow(
                    title: L("记住最近截图", "Remember Recent Captures"),
                    help: L("保留最近 5 次截图和标注，关闭立即清除。", "Keeps the last 5 captures and annotations; turning off clears them.")
                ) {
                    SettingsToggle(isOn: rememberScreenshotScreenBinding)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("编号自动重排", "Auto-Renumber"),
                    help: L("删除带编号标注后自动补齐序号。", "Closes numbering gaps after deleting a numbered annotation.")
                ) {
                    SettingsToggle(isOn: screenshotRenumberBinding)
                }
            }
        }
    }

    private var historyStorageSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsGroup(
                title: L("历史与存储预算", "History & Storage Budget"),
                help: L("收藏与收藏夹长期保留，不计入普通历史上限。", "Favorites and collections are kept indefinitely and excluded from limits."),
                footer: L("当前占用：\(historyUsageSummary)", "Current usage: \(historyUsageSummary)")
            ) {
                budgetRow(title: L("历史记录上限", "Max History Items"), text: $historyCountText, unit: L("条", "items"), range: ClipboardHistoryLimits.minimumRecordCount...ClipboardHistoryLimits.maximumRecordCount)
                SettingsDivider()
                budgetRow(title: L("单条文本上限", "Max Text Item Size"), text: $historyTextItemText, unit: "MiB", range: 1...64)
                SettingsDivider()
                budgetRow(title: L("文本总量上限", "Total Text Budget"), text: $historyTotalText, unit: "MiB", range: 16...16_384)
                SettingsDivider()
                budgetRow(title: L("单张图片上限", "Max Image Size"), text: $historyImageText, unit: "MiB", range: 1...512)
                SettingsDivider()
                budgetRow(title: L("单张图片像素上限", "Max Image Pixels"), text: $historyPixelsText, unit: "MP", range: 1...250)
                SettingsDivider()
                budgetRow(title: L("图片磁盘总量", "Total Image Disk Budget"), text: $historyDiskText, unit: "GiB", range: 1...1_024)
                SettingsDivider()
                SettingsRow(
                    title: L("历史保留时间", "Retention Period"),
                    help: L("选「永久」仍受条数和容量上限约束。", "\"Forever\" is still bounded by count and storage limits.")
                ) {
                    HStack(spacing: 8) {
                        SettingsBudgetField(text: $historyRetentionText, range: 0...ClipboardHistoryLimits.maximumRetentionDays, unit: L("天", "days"))
                        Toggle(L("永久", "Forever"), isOn: Binding(
                            get: { historyRetentionText == "0" },
                            set: { if $0 { historyRetentionText = "0" } else if historyRetentionText == "0" { historyRetentionText = "30" } }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                    }
                }
            }

            if let historyDraftError {
                Label(historyDraftError, appSymbol: "xmark.octagon.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PanelDesign.warning)
            }
            if let historyRiskMessage {
                Label(historyRiskMessage, appSymbol: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(PanelDesign.warning)
            }

            HStack {
                Button(L("恢复默认值", "Reset")) {
                    historyDraft = .default
                    loadHistoryDraftFields()
                    historyDraftError = nil
                    historyRiskMessage = nil
                }
                .buttonStyle(CapsuleActionButtonStyle())
                Spacer()
                Button(L("应用预算", "Apply")) {
                    Task { @MainActor in await applyHistoryDraft() }
                }
                    .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
            }

            SettingsGroup(title: L("清空", "Clear")) {
                SettingsRow(
                    title: L("清空历史记录", "Clear History"),
                    help: L("可选是否保留收藏；待办与二维码不受影响。", "Optional favorite retention; todos and QR codes are kept.")
                ) {
                    Button {
                        confirmClearHistory()
                    } label: {
                        Label(L("清空历史…", "Clear…"), appSymbol: "trash")
                    }
                    .buttonStyle(CapsuleActionButtonStyle())
                    .disabled(isClearingHistory)
                }
            }

            if let clearHistoryMessage {
                Label(
                    clearHistoryMessage,
                    appSymbol: clearHistorySucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(clearHistorySucceeded ? PanelDesign.success : PanelDesign.danger)
            }
        }
        .alert(L("确认清理历史记录？", "Confirm History Cleanup?"), isPresented: $showHistoryCleanupConfirmation) {
            Button(L("取消", "Cancel"), role: .cancel) {
                pendingHistoryLimits = nil
                pendingHistoryPreview = nil
            }
            Button(L("确认并应用", "Apply"), role: .destructive) {
                guard let pendingHistoryLimits else { return }
                let expectedRevision = pendingHistoryPreview?.revision
                Task { @MainActor in
                    if await appState.applyHistoryLimits(pendingHistoryLimits, expectedRevision: expectedRevision) {
                        historyDraft = pendingHistoryLimits
                        loadHistoryDraftFields()
                        historyDraftError = nil
                    } else {
                        historyDraftError = appState.persistenceMessage ?? L("历史数据已变化，请重新预估后再应用。", "History data changed. Re-estimate before applying.")
                    }
                    self.pendingHistoryLimits = nil
                    self.pendingHistoryPreview = nil
                }
            }
        } message: {
            if let preview = pendingHistoryPreview {
                let textSize = ByteCountFormatter.string(fromByteCount: preview.textBytes, countStyle: .file)
                let imageSize = ByteCountFormatter.string(fromByteCount: preview.imageBytes, countStyle: .file)
                Text(
                    L(
                        "预计删除 \(preview.recordCount) 条记录，释放文本 \(textSize)、图片 \(imageSize)。",
                        "Will remove \(preview.recordCount) items, freeing \(textSize) of text and \(imageSize) of images."
                    )
                )
            }
        }
        .onAppear { loadHistoryDraftFields() }
    }

    /// 系统确认框可以带复选框：默认保留收藏和收藏夹，勾选后一起删除。
    private func confirmClearHistory() {
        Task { @MainActor in
            let total = appState.historyUsage.recordCount
            let removable = await appState.historyDeletionCount(.all(includingFavorites: false)) ?? total
            let protected = max(0, total - removable)
            let groupCount = appState.groups.count
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("清空剪贴板历史？", "Clear Clipboard History?")
            alert.informativeText = L(
                "当前共 \(total) 条记录，其中收藏 \(protected) 条默认保留。将删除历史记录和对应的图片，此操作无法撤销；待办和二维码不受影响。",
                "\(total) items total (\(protected) favorites kept by default). This deletes history items and their images and cannot be undone. Todos and QR codes are kept."
            )
            let includeFavorites = NSButton(
                checkboxWithTitle: groupCount > 0
                    ? L("同时删除收藏和 \(groupCount) 个收藏夹", "Also delete favorites and \(groupCount) collections")
                    : L("同时删除收藏项", "Also delete favorites"),
                target: nil,
                action: nil
            )
            includeFavorites.state = .off
            includeFavorites.isEnabled = protected > 0 || groupCount > 0
            alert.accessoryView = includeFavorites
            let clearButton = alert.addButton(withTitle: L("清空", "Clear"))
            clearButton.hasDestructiveAction = true
            alert.addButton(withTitle: L("取消", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            isClearingHistory = true
            defer { isClearingHistory = false }
            if let removed = await appState.clearHistory(includingFavorites: includeFavorites.state == .on) {
                clearHistoryMessage = removed > 0
                    ? L("已清空 \(removed) 条记录。", "Cleared \(removed) items.")
                    : L("没有可清空的记录。", "No items to clear.")
                clearHistorySucceeded = true
            } else {
                clearHistoryMessage = appState.persistenceMessage ?? L("清空失败。", "Failed to clear history.")
                clearHistorySucceeded = false
            }
        }
    }

    private var historyUsageSummary: String {
        let textSize = ByteCountFormatter.string(fromByteCount: appState.historyUsage.textBytes, countStyle: .file)
        let imageSize = ByteCountFormatter.string(fromByteCount: appState.historyUsage.imageBytes, countStyle: .file)
        return L(
            "\(appState.historyUsage.recordCount) 条，文本 \(textSize)，图片 \(imageSize)",
            "\(appState.historyUsage.recordCount) items, \(textSize) text, \(imageSize) images"
        )
    }

    private func budgetRow(title: String, text: Binding<String>, unit: String, range: ClosedRange<Int>) -> some View {
        SettingsRow(title: title) {
            SettingsBudgetField(text: text, range: range, unit: unit)
        }
    }

    private func loadHistoryDraftFields() {
        historyCountText = "\(historyDraft.maximumRecordCount)"
        historyTextItemText = "\(max(1, historyDraft.maximumTextItemBytes / 1_048_576))"
        historyTotalText = "\(max(16, historyDraft.maximumTotalTextBytes / 1_048_576))"
        historyImageText = "\(max(1, historyDraft.maximumImageBytes / 1_048_576))"
        historyPixelsText = "\(max(1, historyDraft.maximumImagePixels / 1_000_000))"
        historyDiskText = "\(max(1, historyDraft.maximumImageDiskBytes / 1_073_741_824))"
        historyRetentionText = "\(historyDraft.retentionDays)"
    }

    private func applyHistoryDraft() async {
        do {
            let limits = ClipboardHistoryLimits(
                retentionDays: try parseBudgetInt(historyRetentionText, field: L("保留时间", "Retention Period")),
                maximumRecordCount: try parseBudgetInt(historyCountText, field: L("记录条数", "Max History Items")),
                maximumTextItemBytes: try multiplied(parseBudgetInt(historyTextItemText, field: L("单条文本", "Max Text Item Size")), by: 1_048_576, field: L("单条文本", "Max Text Item Size")),
                maximumTotalTextBytes: Int64(try multiplied(parseBudgetInt(historyTotalText, field: L("文本总量", "Total Text Budget")), by: 1_048_576, field: L("文本总量", "Total Text Budget"))),
                maximumImageBytes: Int64(try multiplied(parseBudgetInt(historyImageText, field: L("单张图片", "Max Image Size")), by: 1_048_576, field: L("单张图片", "Max Image Size"))),
                maximumImagePixels: Int64(try multiplied(parseBudgetInt(historyPixelsText, field: L("图片像素", "Max Image Pixels")), by: 1_000_000, field: L("图片像素", "Max Image Pixels"))),
                maximumImageDiskBytes: try multiplied(parseBudgetInt(historyDiskText, field: L("图片磁盘总量", "Total Image Disk Budget")), by: 1_073_741_824, field: L("图片磁盘总量", "Total Image Disk Budget"))
            )
            let validated = try limits.validated()
            historyDraftError = nil
            historyRiskMessage = validated.exceedsDefaultRiskThreshold ? L("当前预算高于默认值 4 倍，请确认磁盘和内存空间充足。", "Current budget is over 4x the default. Ensure sufficient disk space and memory.") : nil
            switch await appState.previewHistoryLimits(validated) {
            case let .failure(error):
                historyDraftError = L("预算校验失败：\(error.localizedDescription)", "Budget validation failed: \(error.localizedDescription)")
            case let .success(preview) where !preview.isEmpty:
                pendingHistoryLimits = validated
                pendingHistoryPreview = preview
                showHistoryCleanupConfirmation = true
            case let .success(preview):
                if await appState.applyHistoryLimits(validated, expectedRevision: preview.revision) {
                    historyDraft = validated
                } else {
                    historyDraftError = appState.persistenceMessage ?? L("历史数据已变化，请重新预估后再应用。", "History data changed. Re-estimate before applying.")
                }
            }
        } catch {
            historyDraftError = error.localizedDescription
        }
    }

    private func parseBudgetInt(_ text: String, field: String) throws -> Int {
        do {
            let value = try HistoryBudgetInputParser.parseUnsignedInteger(
                text,
                range: 0...Int64.max
            )
            guard value <= Int64(Int.max) else { throw HistoryBudgetInputError.overflow }
            return Int(value)
        } catch HistoryBudgetInputError.overflow {
            throw BudgetInputError.overflow(field)
        } catch {
            throw BudgetInputError.invalid(field)
        }
    }

    private func multiplied(_ value: Int, by multiplier: Int, field: String) throws -> Int {
        do {
            let result = try HistoryBudgetInputParser.scaled(Int64(value), by: Int64(multiplier))
            guard result <= Int64(Int.max) else { throw HistoryBudgetInputError.overflow }
            return Int(result)
        } catch {
            throw BudgetInputError.overflow(field)
        }
    }

    private func multiplied(_ value: Int, by multiplier: Int64, field: String) throws -> Int64 {
        do {
            return try HistoryBudgetInputParser.scaled(Int64(value), by: multiplier)
        } catch {
            throw BudgetInputError.overflow(field)
        }
    }

    private var recordingSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(title: L("录制参数", "Recording Parameters")) {
                SettingsRow(
                    title: L("默认时长", "Default Duration"),
                    help: L("录制前会按选区估算文件大小。", "Estimated file size is shown before recording.")
                ) {
                    SettingsNumericControl(
                        value: recordDurationBinding,
                        range: ScreenRecordSettings.durationSecondsRange,
                        unit: "s"
                    )
                }

                SettingsDivider()

                SettingsRow(title: L("默认帧率", "Default Frame Rate")) {
                    Picker(L("默认帧率", "Default Frame Rate"), selection: recordFPSBinding) {
                        ForEach(ScreenRecordSettings.allowedFrameRates, id: \.self) { fps in
                            Text("\(fps) fps").tag(fps)
                        }
                    }
                    .settingsMenuPicker()
                }

                SettingsDivider()

                SettingsRow(title: L("默认格式", "Default Format")) {
                    SettingsSegmentedPicker(
                        selection: recordFormatBinding,
                        options: ScreenRecordFileFormat.allCases.map {
                            .init(value: $0, title: $0.displayName)
                        }
                    )
                }

                SettingsDivider()

                SettingsRow(title: L("画质", "Quality")) {
                    SettingsSegmentedPicker(
                        selection: recordQualityBinding,
                        options: ScreenRecordQuality.allCases.map {
                            .init(value: $0, title: $0.displayName)
                        }
                    )
                }
            }

            SettingsGroup(title: L("画面叠加", "Overlays")) {
                SettingsRow(title: L("开始前倒计时", "Countdown Before Start")) {
                    SettingsToggle(isOn: recordCountdownBinding)
                }

                SettingsDivider()

                SettingsRow(title: L("显示光标", "Show Cursor")) {
                    SettingsToggle(isOn: recordShowsCursorBinding)
                }

                SettingsDivider()

                SettingsRow(title: L("点击效果", "Click Effects")) {
                    SettingsToggle(isOn: recordClickEffectsBinding)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("按键显示", "Keystroke HUD"),
                    help: L("需要辅助功能权限。", "Requires Accessibility permission.")
                ) {
                    SettingsToggle(isOn: recordKeyHUDBinding)
                }
            }

            SettingsGroup(
                title: L("声音", "Audio"),
                help: L("仅 MP4 支持录音；同时开启会混成单轨。", "MP4 only (no audio in GIF). Both sources mix into one track.")
            ) {
                SettingsRow(title: L("录制系统声音", "Record System Audio")) {
                    SettingsToggle(isOn: recordSystemAudioBinding)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("录制麦克风", "Record Microphone"),
                    detail: recordMicrophoneDetail,
                    help: L("使用系统默认输入设备录制语音。", "Records from the default input device.")
                ) {
                    SettingsToggle(isOn: recordMicrophoneBinding)
                        .disabled(!ScreenRecordMicrophoneCapture.isSupported)
                }
            }

            SettingsGroup(
                title: L("自动运镜", "Auto Zoom"),
                help: L("录完按点击位置自动推拉镜头，仅 MP4 生效。", "Zooms and pans toward clicks after recording (MP4 only).")
            ) {
                SettingsRow(title: L("自动运镜", "Auto Zoom")) {
                    SettingsToggle(isOn: recordAutoZoomBinding)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("镜头", "Zoom"),
                    help: L("远：最高 1.5×；近：最高 2.2×。", "Wide: up to 1.5×; Tight: up to 2.2×.")
                ) {
                    SettingsSegmentedPicker(
                        selection: recordAutoZoomIntensityBinding,
                        options: ScreenRecordAutoZoomIntensity.allCases.map {
                            .init(value: $0, title: $0.displayName)
                        }
                    )
                    .disabled(!appState.settings.screenRecordSettings.autoZoomEnabled)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("灵敏度", "Sensitivity"),
                    help: L("高：空闲时更快拉远；低：停留更久。", "High: zooms out faster when idle; Low: holds longer.")
                ) {
                    SettingsSegmentedPicker(
                        selection: recordAutoZoomSensitivityBinding,
                        options: ScreenRecordAutoZoomSensitivity.allCases.map {
                            .init(value: $0, title: $0.displayName)
                        }
                    )
                    .disabled(!appState.settings.screenRecordSettings.autoZoomEnabled)
                }
            }
        }
    }

    private var recordSystemAudioBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.recordSystemAudio
        } set: { value in
            appState.updateSettings { $0.screenRecordSettings.recordSystemAudio = value }
        }
    }

    /// 打开麦克风前先申请权限；没有权限时开关保持关闭并说明原因。
    private var recordMicrophoneBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.recordMicrophone
        } set: { value in
            guard value else {
                appState.updateSettings { $0.screenRecordSettings.recordMicrophone = false }
                return
            }
            Task { @MainActor in
                let granted = await ScreenRecordMicrophoneCapture.requestAccess()
                microphoneDenied = !granted
                appState.updateSettings { $0.screenRecordSettings.recordMicrophone = granted }
            }
        }
    }

    private var recordMicrophoneDetail: String? {
        if !ScreenRecordMicrophoneCapture.isSupported {
            return L("当前构建不支持麦克风录制", "Microphone unavailable in this build")
        }
        if microphoneDenied {
            return L("无麦克风权限，请在「系统设置 › 隐私与安全性 › 麦克风」中允许", "Microphone denied. Allow PastePlus in System Settings › Privacy & Security › Microphone")
        }
        return nil
    }

    private var exportDirectoryDetail: String {
        let path = appState.settings.exportDirectoryPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            return L("默认（下载）", "Default (Downloads)")
        }
        return path
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择", "Choose")
        panel.message = L("选择图片与下载默认保存目录", "Choose the default folder for images and downloads")
        panel.directoryURL = ClipboardRecordExport.resolvedDirectory(
            configuredPath: appState.settings.exportDirectoryPath
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.updateSettings {
            $0.exportDirectoryPath = url.path
        }
    }

    private var markdownExportDirectoryDetail: String {
        let path = appState.settings.markdownExportDirectoryPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            return L("默认（下载）", "Default (Downloads)")
        }
        return path
    }

    private func chooseMarkdownExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择", "Choose")
        panel.message = L("选择收藏夹 Markdown 导出默认保存目录", "Choose the default folder for Markdown collection exports")
        panel.directoryURL = ClipboardRecordExport.resolvedDirectory(
            configuredPath: appState.settings.markdownExportDirectoryPath
        )
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.updateSettings {
            $0.markdownExportDirectoryPath = url.path
        }
    }

    private var recordPathDetail: String {
        let path = appState.settings.screenRecordSettings.outputDirectoryPath
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            return L("默认：影片/PastePlus", "Default: Movies/PastePlus")
        }
        return path
    }

    private func chooseRecordOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = L("选择", "Choose")
        panel.message = L("选择录屏文件默认保存目录", "Choose the default folder for screen recordings")
        let current = appState.settings.screenRecordSettings.outputDirectoryPath
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        appState.updateSettings {
            $0.screenRecordSettings.outputDirectoryPath = url.path
        }
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup(
                title: L("全局快捷键", "Global Shortcuts"),
                help: L("全局生效；F1–F20 可单键设置。", "Works in any app. F1–F20 work without modifiers.")
            ) {
                SettingsRow(title: L("历史快捷键", "History Shortcut")) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .history))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(title: L("待办快捷键", "Todos Shortcut")) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .todo))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("在历史面板中打开待办", "Open Todos in History Panel"),
                    detail: openTodoInHistoryShortcutDetail,
                    isEnabled: appState.settings.historyTabs.containsTodos
                ) {
                    SettingsToggle(isOn: openTodoInHistoryPanelBinding)
                        .disabled(!appState.settings.historyTabs.containsTodos)
                }

                SettingsDivider()

                SettingsRow(title: L("拼图快捷键", "Collage Shortcut")) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .collage))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(title: L("截图快捷键", "Screenshot Shortcut")) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .screenshot))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("截图 OCR 快捷键", "Screenshot OCR Shortcut"),
                    help: L("识别文字并翻译（macOS 15+）。", "Recognize and translate text (macOS 15+).")
                ) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .ocrScreenshot))
                        .frame(width: 170, height: 28)
                }
            }

            SettingsGroup(
                title: L("面板内快捷键", "In-Panel Shortcuts"),
                help: L("仅在历史面板或截图标注时生效。", "Active only in the history panel or screenshot annotation.")
            ) {
                SettingsRow(
                    title: L("贴图快捷键", "Pin Shortcut"),
                    help: L("将截图或历史项贴到屏幕。", "Pin a screenshot or history item.")
                ) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .pin))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("收藏／取消收藏", "Favorite"),
                    help: L("切换选中历史项的收藏状态。", "Toggle favorite on the selected item.")
                ) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .favorite))
                        .frame(width: 170, height: 28)
                }
            }

            SettingsGroup(
                title: L("截图面板快捷键", "Screenshot Panel Shortcuts"),
                help: L(
                    "仅在截图面板出现后才能触发（复制、保存、长截图、OCR、录屏与取色需先框选区域）；输入文字标注时单键快捷键会自动暂停，避免误触。",
                    "Only active after the screenshot panel appears (Copy, Save, Long Screenshot, OCR, Record, and Color Picker require an active selection). Single-key shortcuts pause while typing text annotations."
                )
            ) {
                SettingsRow(
                    title: L("复制快捷键", "Copy Shortcut"),
                    help: L("截图标注时复制当前画面。", "Copy during screenshot annotation.")
                ) {
                    ShortcutRecorderView(hotKey: assignmentBinding(for: .copy))
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("保存图片", "Save Screenshot"),
                    help: L("将当前截图导出为 PNG 文件。", "Export the screenshot as a PNG file.")
                ) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .screenshotSave),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("长截图", "Long Screenshot"),
                    help: L("滚动选区内容并自动拼接长图。", "Scroll inside the region to stitch a long image.")
                ) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .screenshotLongCapture),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("文字识别（OCR）", "OCR Text"),
                    help: L("识别截图中的文字，支持复制与翻译。", "Recognize text in the capture to copy or translate.")
                ) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .screenshotOCR),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("区域录屏", "Record Region"),
                    help: L("录制选区画面并导出为 MP4 或 GIF。", "Record the selected region as MP4 or GIF.")
                ) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .screenshotRecord),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(
                    title: L("取色器", "Color Picker"),
                    help: L("吸取屏幕像素颜色，单击即可复制。", "Sample any pixel color; click to copy.")
                ) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .screenshotColorPicker),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(title: L("上一截图区域", "Prev Region")) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .previousScreenshotRegion),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }

                SettingsDivider()

                SettingsRow(title: L("下一截图区域", "Next Region")) {
                    ShortcutRecorderView(
                        hotKey: assignmentBinding(for: .nextScreenshotRegion),
                        allowsSingleKey: true
                    )
                        .frame(width: 170, height: 28)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                SettingsGroupHeader(
                    title: L("快速操作", "Quick Actions"),
                    help: L(
                        "全局可用；文本含链接，按历史顺序取第 1–5 项（收藏按最近收藏），下载存至「通用 › 文件保存」中的位置。",
                        "Global; Text includes links. Picks #1–5 from history (Favorites by newest). Downloads save to the folder in General › File Saving."
                    )
                ) {
                    Button {
                        var next = draftAssignmentSet
                        next.quickActions.append(QuickActionBinding())
                        applyDraftHotKeys(next)
                    } label: {
                        Label(L("添加规则", "Add Rule"), appSymbol: "plus")
                    }
                    .buttonStyle(CapsuleActionButtonStyle())
                }

                SettingsGroup {
                    if !quickActions.isEmpty {
                        quickActionHeaderRow
                    }
                    ForEach(quickActions) { binding in
                        SettingsDivider()
                        quickActionRow(binding)
                    }
                    if quickActions.isEmpty {
                        Text(L("暂无规则，点击右上角添加。", "No rules yet. Click Add Rule to create one."))
                            .font(PanelDesign.captionFont)
                            .foregroundStyle(PanelDesign.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    applyDraftHotKeys(draftAssignmentSet)
                } label: {
                    Label(L("应用快捷键", "Apply"), appSymbol: "checkmark")
                }
                .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
                .disabled(!hotKeysHaveChanges)

                Button {
                    applyDraftHotKeys(HotKeyAssignmentSet.from(settings: AppSettings()))
                } label: {
                    Label(L("恢复默认", "Reset"), appSymbol: "arrow.counterclockwise")
                }
                .buttonStyle(CapsuleActionButtonStyle())
            }

            SettingsFootnote(L("冲突时覆盖原项（截图快捷键优先）；按 Delete 清空。", "Conflicts replace previous bindings (screenshot shortcuts protected). Press Delete to clear."))

            if let hotKeyMessage = appState.hotKeyMessage {
                let isSuccess = hotKeyMessage.hasPrefix("快捷键已应用") || hotKeyMessage.hasPrefix("Shortcuts applied")
                let isHardFailure = hotKeyMessage.contains("失败")
                    || hotKeyMessage.contains("其他应用")
                    || hotKeyMessage.localizedCaseInsensitiveContains("failed")
                    || hotKeyMessage.localizedCaseInsensitiveContains("another app")
                Label(
                    hotKeyMessage,
                    appSymbol: isSuccess
                        ? "checkmark.circle.fill"
                        : "exclamationmark.triangle.fill"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(
                    isSuccess
                        ? PanelDesign.success
                        : (isHardFailure ? PanelDesign.danger : PanelDesign.warning)
                )
            }
        }
    }

    private var permissionSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        AppIcon(
                            systemName: "accessibility",
                            size: .sm,
                            style: .badge(Color.indigo)
                        )
                        Text(L("辅助功能权限", "Accessibility Permission"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PanelDesign.textPrimary)
                        Spacer()
                        Label(
                            accessibilityGranted ? L("已授权", "Granted") : L("未授权", "Not Granted"),
                            appSymbol: accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accessibilityGranted ? PanelDesign.success : PanelDesign.warning)
                    }

                    Text(appState.permissionMessage ?? L("用于自动粘贴与按键显示；未授权仍可复制。", "For auto-paste and keystroke HUD; copying still works without it."))
                        .font(.system(size: 12))
                        .foregroundStyle(PanelDesign.textMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button {
                            openAccessibilitySettings()
                        } label: {
                            Label(L("打开系统设置", "Open Settings"), appSymbol: "gearshape")
                        }
                        .buttonStyle(CapsuleActionButtonStyle(isProminent: !accessibilityGranted))

                        Button {
                            refreshAccessibilityStatus()
                            DiagnosticLogger.info(
                                .permission,
                                "refresh ax=\(accessibilityGranted) screen=\(screenCaptureGranted)"
                            )
                        } label: {
                            Label(L("刷新状态", "Refresh"), appSymbol: "arrow.clockwise")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }
                .padding(14)
            }

            SettingsGroup {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        AppIcon(
                            systemName: "rectangle.dashed.badge.record",
                            size: .sm,
                            style: .badge(Color.red)
                        )
                        Text(L("屏幕录制权限", "Screen Recording Permission"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PanelDesign.textPrimary)
                        Spacer()
                        Label(
                            screenCaptureGranted ? L("已授权", "Granted") : L("未授权", "Not Granted"),
                            appSymbol: screenCaptureGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(screenCaptureGranted ? PanelDesign.success : PanelDesign.warning)
                    }

                    Text(L("用于截图与录屏；更新版本后可能需重新授权。", "For screenshots and recording; may need re-granting after updates."))
                        .font(.system(size: 12))
                        .foregroundStyle(PanelDesign.textMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button {
                            openScreenCaptureSettings()
                        } label: {
                            Label(L("打开系统设置", "Open Settings"), appSymbol: "gearshape")
                        }
                        .buttonStyle(CapsuleActionButtonStyle(isProminent: !screenCaptureGranted))

                        Button {
                            let before = screenCaptureGranted
                            _ = CGRequestScreenCaptureAccess()
                            refreshScreenCaptureStatus()
                            DiagnosticLogger.info(
                                .permission,
                                "requestScreenCapture before=\(before) after=\(screenCaptureGranted)"
                            )
                        } label: {
                            Label(L("请求权限", "Grant"), appSymbol: "hand.raised")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())

                        Button {
                            refreshScreenCaptureStatus()
                            DiagnosticLogger.info(
                                .permission,
                                "refresh ax=\(accessibilityGranted) screen=\(screenCaptureGranted)"
                            )
                        } label: {
                            Label(L("刷新状态", "Refresh"), appSymbol: "arrow.clockwise")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }
                }
                .padding(14)
            }
        }
    }

    private var diagnosticsSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("反馈问题或建议", "Send Feedback"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(PanelDesign.textPrimary)
                        Text(L("附带诊断日志至 \(FeedbackMailPolicy.recipient)", "Includes logs, sent to \(FeedbackMailPolicy.recipient)"))
                            .font(.system(size: 11))
                            .foregroundStyle(PanelDesign.textMuted)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button {
                        sendFeedback()
                    } label: {
                        Label(L("发送反馈", "Send Feedback"), appSymbol: "envelope")
                    }
                    .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
                }
                .padding(14)
            }

            SettingsGroup {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("仅记录运行与权限状态，不包含剪贴板、待办或截图内容。", "Logs runtime and permission status only — never clipboard, todos, or screenshots."))
                        .font(.system(size: 12))
                        .foregroundStyle(PanelDesign.textMuted)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button {
                            exportDiagnostics()
                        } label: {
                            Label(L("导出日志", "Export"), appSymbol: "square.and.arrow.up")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())

                        Button {
                            DiagnosticLogger.revealInFinder()
                        } label: {
                            Label(L("在访达中显示", "Reveal"), appSymbol: "folder")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())

                        Button {
                            DiagnosticLogger.clear()
                            DiagnosticLogger.info(.settings, "logs cleared")
                            diagnosticsMessage = L("日志已清空。", "Logs cleared.")
                            diagnosticsSucceeded = true
                        } label: {
                            Label(L("清空日志", "Clear"), appSymbol: "trash")
                        }
                        .buttonStyle(CapsuleActionButtonStyle())
                    }

                    if let diagnosticsMessage {
                        Label(
                            diagnosticsMessage,
                            appSymbol: diagnosticsSucceeded
                                ? "checkmark.circle.fill"
                                : "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(diagnosticsSucceeded ? PanelDesign.success : PanelDesign.danger)
                    }
                }
                .padding(14)
            }
        }
    }

    /// 默认邮件应用是「邮件」时直接带上日志附件；否则（Outlook、网页邮箱等）用 mailto 打开
    /// 用户选的默认邮件应用，并在访达中选中日志，让用户手动拖进邮件。
    /// `composeEmail` 总是走「邮件」，不能在用户另选了默认邮件应用时使用。
    private func sendFeedback() {
        let snapshot = DiagnosticLogger.makeSnapshot(from: appState)
        let subject = FeedbackMailPolicy.subject(snapshot: snapshot)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PastePlus-Feedback", isDirectory: true)
        let logURL = directory.appendingPathComponent(DiagnosticLogPolicy.exportFileName(date: Date()))
        var attachment: URL?
        do {
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try DiagnosticLogger.writeExport(to: logURL, snapshot: snapshot)
            attachment = logURL
        } catch {
            DiagnosticLogger.error(.settings, "feedback log export failed")
        }

        let defaultMailApp = NSWorkspace.shared
            .urlForApplication(toOpen: URL(string: "mailto:\(FeedbackMailPolicy.recipient)")!)
            .flatMap { Bundle(url: $0)?.bundleIdentifier }
        if let attachment, defaultMailApp == "com.apple.mail",
           let service = NSSharingService(named: .composeEmail) {
            let items: [Any] = [FeedbackMailPolicy.body(snapshot: snapshot, attachesLog: true), attachment]
            service.recipients = [FeedbackMailPolicy.recipient]
            service.subject = subject
            if service.canPerform(withItems: items) {
                service.perform(withItems: items)
                diagnosticsMessage = L("已打开邮件草稿，诊断日志已作为附件。", "Opened mail draft with diagnostic logs attached.")
                diagnosticsSucceeded = true
                DiagnosticLogger.info(.settings, "feedback compose with attachment")
                return
            }
        }

        let body = FeedbackMailPolicy.body(snapshot: snapshot, attachesLog: false)
        guard let url = FeedbackMailPolicy.mailtoURL(subject: subject, body: body),
              NSWorkspace.shared.open(url) else {
            diagnosticsMessage = L("未找到可用的邮件应用，请手动发送到 \(FeedbackMailPolicy.recipient)。", "No mail client found. Please send manually to \(FeedbackMailPolicy.recipient).")
            diagnosticsSucceeded = false
            DiagnosticLogger.warn(.settings, "feedback no mail client")
            if let attachment { NSWorkspace.shared.activateFileViewerSelecting([attachment]) }
            return
        }
        if let attachment {
            NSWorkspace.shared.activateFileViewerSelecting([attachment])
            diagnosticsMessage = L("已打开邮件应用，请把访达中选中的日志拖进邮件。", "Opened your mail app. Drag the selected log file from Finder into the email.")
        } else {
            diagnosticsMessage = L("已打开邮件应用；日志生成失败，可稍后用“导出日志”补发。", "Opened your mail app. Log export failed; you can attach it later using \"Export\".")
        }
        diagnosticsSucceeded = attachment != nil
        DiagnosticLogger.info(.settings, "feedback compose via mailto")
    }

    private func exportDiagnostics() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = DiagnosticLogPolicy.exportFileName(date: Date())
        panel.title = L("导出诊断日志", "Export Diagnostic Logs")
        panel.message = L("导出后发给开发者，用于排查快捷键或截图无法唤起的问题。", "Export and send to the developer to troubleshoot shortcut or screenshot issues.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiagnosticLogger.writeExport(
                to: url,
                snapshot: DiagnosticLogger.makeSnapshot(from: appState)
            )
            diagnosticsMessage = L("已导出 \(url.lastPathComponent)", "Exported \(url.lastPathComponent)")
            diagnosticsSucceeded = true
            DiagnosticLogger.info(.settings, "export ok")
        } catch {
            diagnosticsMessage = L("导出失败：\(error.localizedDescription)", "Export failed: \(error.localizedDescription)")
            diagnosticsSucceeded = false
            DiagnosticLogger.error(.settings, "export failed")
        }
    }

    /// 每条规则分两行，给现有窄设置面板留足录制空间。
    private static let quickActionRecorderWidth: CGFloat = 150

    /// 列标题：左侧规则三段、右侧快捷键，与下方每一行的列对齐。
    private var quickActionHeaderRow: some View {
        HStack(spacing: 8) {
            Text(L("动作 · 来源 · 序号", "Action · Source · Position"))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(L("快捷键", "Shortcut"))
                .frame(width: Self.quickActionRecorderWidth, alignment: .leading)
            Color.clear
                .frame(width: PanelDesign.toolbarIconSize, height: 1)
        }
        .font(PanelDesign.captionFont)
        .foregroundStyle(PanelDesign.textMuted)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    /// 一条规则占一行：规则三段并成一个控件，快捷键与删除按钮固定在右侧成列。
    private func quickActionRow(_ binding: QuickActionBinding) -> some View {
        HStack(spacing: 8) {
            SettingsMenuChip(segments: [
                quickActionSegment(
                    binding, label: L("动作", "Action"), keyPath: \.action,
                    values: QuickAction.allCases, title: \.title
                ),
                quickActionSegment(
                    binding, label: L("来源", "Source"), keyPath: \.source,
                    values: QuickActionSource.allCases, title: \.title
                ),
                quickActionSegment(
                    binding, label: L("序号", "Position"), keyPath: \.position,
                    values: Array(1...5), title: { L("第 \($0) 项", "#\($0)") }
                )
            ])
            .frame(maxWidth: .infinity)

            ShortcutRecorderView(hotKey: assignmentBinding(for: .quickAction(binding.id)))
                .frame(width: Self.quickActionRecorderWidth, height: 28)

            Button {
                var next = draftAssignmentSet
                next.quickActions.removeAll { $0.id == binding.id }
                applyDraftHotKeys(next)
            } label: {
                Image(appSymbol: "trash")
            }
            .buttonStyle(IconOnlyButtonStyle())
            .help(L("删除规则", "Delete Rule"))
            .accessibilityLabel(L("删除规则：\(binding.title)", "Delete Rule: \(binding.title)"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func quickActionSegment<Value: Hashable>(
        _ binding: QuickActionBinding,
        label: String,
        keyPath: WritableKeyPath<QuickActionBinding, Value>,
        values: [Value],
        title: (Value) -> String
    ) -> SettingsMenuChip.Segment {
        let selection = quickActionBinding(for: binding.id, keyPath: keyPath, fallback: binding[keyPath: keyPath])
        let current = selection.wrappedValue
        return SettingsMenuChip.Segment(
            id: label,
            label: label,
            title: title(current),
            options: values.map { value in
                SettingsMenuChip.Option(
                    id: title(value),
                    title: title(value),
                    isSelected: value == current,
                    select: { selection.wrappedValue = value }
                )
            }
        )
    }

    /// 通过稳定 ID 更新选择项，删除其他规则后绑定仍指向原规则。
    private func quickActionBinding<Value>(
        for id: UUID,
        keyPath: WritableKeyPath<QuickActionBinding, Value>,
        fallback: Value
    ) -> Binding<Value> {
        Binding {
            quickActions.first { $0.id == id }?[keyPath: keyPath] ?? fallback
        } set: { value in
            var next = draftAssignmentSet
            guard let index = next.quickActions.firstIndex(where: { $0.id == id }) else { return }
            next.quickActions[index][keyPath: keyPath] = value
            applyDraftHotKeys(next)
        }
    }

    /// 失败后从已保存设置恢复草稿，避免界面与全局行为不一致。
    private func applyDraftHotKeys(_ set: HotKeyAssignmentSet) {
        _ = appState.applyHotKeys(set)
        applyDraftAssignment(HotKeyAssignmentSet.from(settings: appState.settings))
    }

    private var hotKeysHaveChanges: Bool {
        historyHotKey != appState.settings.historyHotKey
            || quickActions != appState.settings.quickActions
            || favoriteHotKey != appState.settings.favoriteHotKey
            || todoHotKey != appState.settings.todoHotKey
            || collageHotKey != appState.settings.collageHotKey
            || screenshotHotKey != appState.settings.screenshotHotKey
            || ocrScreenshotHotKey != appState.settings.ocrScreenshotHotKey
            || pinHotKey != appState.settings.pinHotKey
            || copyHotKey != appState.settings.copyHotKey
            || screenshotSaveHotKey != appState.settings.screenshotSaveHotKey
            || screenshotLongCaptureHotKey != appState.settings.screenshotLongCaptureHotKey
            || screenshotOCRHotKey != appState.settings.screenshotOCRHotKey
            || screenshotRecordHotKey != appState.settings.screenshotRecordHotKey
            || screenshotColorPickerHotKey != appState.settings.screenshotColorPickerHotKey
            || previousScreenshotRegionHotKey != appState.settings.previousScreenshotRegionHotKey
            || nextScreenshotRegionHotKey != appState.settings.nextScreenshotRegionHotKey
    }

    private var draftAssignmentSet: HotKeyAssignmentSet {
        HotKeyAssignmentSet(
            history: historyHotKey,
            todo: todoHotKey,
            collage: collageHotKey,
            screenshot: screenshotHotKey,
            ocrScreenshot: ocrScreenshotHotKey,
            pin: pinHotKey,
            copy: copyHotKey,
            previousScreenshotRegion: previousScreenshotRegionHotKey,
            nextScreenshotRegion: nextScreenshotRegionHotKey,
            quickActions: quickActions,
            favorite: favoriteHotKey,
            screenshotSave: screenshotSaveHotKey,
            screenshotLongCapture: screenshotLongCaptureHotKey,
            screenshotOCR: screenshotOCRHotKey,
            screenshotRecord: screenshotRecordHotKey,
            screenshotColorPicker: screenshotColorPickerHotKey
        )
    }

    private func assignmentBinding(for slot: HotKeySlot) -> Binding<HotKey> {
        Binding {
            draftAssignmentSet.hotKey(for: slot)
        } set: { hotKey in
            applyHotKeyAssignment(hotKey, to: slot)
        }
    }

    private func applyHotKeyAssignment(_ hotKey: HotKey, to slot: HotKeySlot) {
        guard !isApplyingHotKeyAssignment else { return }
        if draftAssignmentSet.hotKey(for: slot) == hotKey { return }
        isApplyingHotKeyAssignment = true
        defer { isApplyingHotKeyAssignment = false }

        let result = HotKeyAssignmentPolicy.assign(hotKey, to: slot, in: draftAssignmentSet)
        if result.rejected, let blockedBy = result.blockedBy {
            appState.hotKeyMessage = L(
                "该组合已被「\(blockedBy.settingsTitle)」占用，截图快捷键不会被替换。",
                "This shortcut is already used by \"\(blockedBy.settingsTitle)\". Screenshot shortcuts cannot be overwritten."
            )
            DiagnosticLogger.warn(.settings, "assign rejected slot=\(slot.settingsTitle) blockedBy=\(blockedBy.settingsTitle)")
            return
        }
        applyDraftAssignment(result.set)
        let applied = appState.applyHotKeys(result.set)
        applyDraftAssignment(HotKeyAssignmentSet.from(settings: appState.settings))
        if applied, !result.cleared.isEmpty {
            let names = result.cleared.map { result.set.settingsTitle(for: $0) }.joined(separator: L("、", ", "))
            appState.hotKeyMessage = L(
                "已与「\(names)」冲突，已清空该项并应用当前快捷键。",
                "Conflicted with \"\(names)\". Cleared the previous binding and applied the new shortcut."
            )
            DiagnosticLogger.info(.settings, "assign cleared \(names) for \(slot.settingsTitle)")
        }
    }

    private func applyDraftAssignment(_ set: HotKeyAssignmentSet) {
        historyHotKey = set.history
        todoHotKey = set.todo
        collageHotKey = set.collage
        screenshotHotKey = set.screenshot
        ocrScreenshotHotKey = set.ocrScreenshot
        pinHotKey = set.pin
        copyHotKey = set.copy
        previousScreenshotRegionHotKey = set.previousScreenshotRegion
        nextScreenshotRegionHotKey = set.nextScreenshotRegion
        quickActions = set.quickActions
        favoriteHotKey = set.favorite
        screenshotSaveHotKey = set.screenshotSave
        screenshotLongCaptureHotKey = set.screenshotLongCapture
        screenshotOCRHotKey = set.screenshotOCR
        screenshotRecordHotKey = set.screenshotRecord
        screenshotColorPickerHotKey = set.screenshotColorPicker
    }

    private func refreshAccessibilityStatus() {
        accessibilityGranted = AXIsProcessTrusted()
        if accessibilityGranted {
            appState.permissionMessage = nil
        }
    }

    private func refreshScreenCaptureStatus() {
        screenCaptureGranted = CGPreflightScreenCaptureAccess()
    }

    private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func openScreenCaptureSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private var languageBinding: Binding<AppLanguage> {
        Binding {
            appState.settings.language
        } set: { value in
            appState.updateSettings { $0.language = value }
        }
    }

    private var themeBinding: Binding<AppTheme> {
        Binding {
            appState.settings.theme
        } set: { value in
            appState.updateSettings { $0.theme = value }
        }
    }

    private var historyPanelStyleBinding: Binding<HistoryPanelStyle> {
        Binding {
            appState.settings.historyPanelStyle
        } set: { value in
            appState.updateSettings { $0.historyPanelStyle = value }
        }
    }

    private var historyPanelPlacementBinding: Binding<HistoryPanelPlacement> {
        Binding {
            appState.settings.historyPanelPlacement
        } set: { value in
            appState.updateSettings { $0.historyPanelPlacement = value }
        }
    }

    private var todoPanelPlacementBinding: Binding<TodoPanelPlacement> {
        Binding {
            appState.settings.todoPanelPlacement
        } set: { value in
            appState.updateSettings { $0.todoPanelPlacement = value }
        }
    }

    private var openTodoInHistoryPanelBinding: Binding<Bool> {
        Binding {
            appState.settings.openTodoInHistoryPanel && appState.settings.historyTabs.containsTodos
        } set: { value in
            appState.updateSettings {
                $0.openTodoInHistoryPanel = value
                $0.normalizeHistoryTabs()
            }
        }
    }

    private var openTodoInHistoryShortcutDetail: String {
        guard appState.settings.historyTabs.containsTodos else {
            return L(
                "「待办」标签当前已隐藏，请先在「通用 › 历史面板标签栏」中开启。",
                "The Todos tab is currently hidden. Enable it in General › History Panel Tabs first."
            )
        }
        if appState.settings.todoHotKey.isAssigned {
            let key = appState.settings.todoHotKey.displayString
            return L(
                "使用待办全局快捷键（\(key)）时，改为打开历史面板并自动选中「待办」标签。",
                "Pressing the Todos global shortcut (\(key)) opens the History panel and selects the Todos tab."
            )
        }
        return L(
            "使用待办全局快捷键时，改为打开历史面板并自动选中「待办」标签。",
            "Pressing the Todos global shortcut opens the History panel and selects the Todos tab."
        )
    }

    private func historyPanelStyleTitle(_ style: HistoryPanelStyle) -> String {
        switch style {
        case .cards: L("标准卡片栏", "Cards")
        case .clothesline: L("晾衣架", "Clothesline")
        case .cursor: L("跟随光标", "Cursor")
        }
    }

    private var historyPanelStyleHelp: String {
        L(
            "标准卡片栏：贴边横向卡片列表。\n晾衣架：透明底，卡片挂在横杆上，支持拖拽粘贴。\n跟随光标：指针旁弹出，输入搜索，Tab 切分类，回车粘贴。",
            "Cards: Edge-docked horizontal card strip.\nClothesline: Transparent bar with hanging draggable cards.\nCursor: Compact menu by pointer; type to search, Tab for tabs, Return to paste."
        )
    }

    private var pausedBinding: Binding<Bool> {
        Binding {
            appState.settings.isMonitoringPaused
        } set: { value in
            appState.updateSettings { $0.isMonitoringPaused = value }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding {
            appState.launchAtLoginStatus.isSwitchOn
        } set: { value in
            appState.setLaunchAtLoginEnabled(value)
        }
    }

    private var retentionBinding: Binding<Int> {
        Binding {
            appState.settings.retentionDays
        } set: { value in
            appState.updateSettings { $0.retentionDays = value }
            appState.cleanupExpiredRecords()
        }
    }

    private var autoHideBinding: Binding<Bool> {
        Binding {
            appState.settings.autoHidePanels
        } set: { value in
            appState.updateSettings { $0.autoHidePanels = value }
        }
    }

    private var maxImageBinding: Binding<Int> {
        Binding {
            appState.settings.maxImageBytes / 1024 / 1024
        } set: { value in
            appState.updateSettings { $0.maxImageBytes = value * 1024 * 1024 }
        }
    }

    private var screenshotCornerBinding: Binding<Int> {
        Binding {
            Int(appState.settings.screenshotStyle.cornerRadius.rounded())
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.cornerRadius = Double(value)
            }
        }
    }

    private var screenshotPaddingBinding: Binding<Int> {
        Binding {
            Int(appState.settings.screenshotStyle.contentPadding.rounded())
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.contentPadding = Double(value)
            }
        }
    }

    private var screenshotShadowBinding: Binding<Bool> {
        Binding {
            appState.settings.screenshotStyle.shadowEnabled
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.shadowEnabled = value
            }
        }
    }

    private var screenshotElementSnapDelayBinding: Binding<Double> {
        Binding {
            Double(ScreenshotStyle.clampedElementSnapDelayMilliseconds(
                appState.settings.screenshotStyle.elementSnapDelayMilliseconds
            ))
        } set: { value in
            let snapped = ScreenshotStyle.clampedElementSnapDelayMilliseconds(Int(value.rounded()))
            appState.updateSettings {
                $0.screenshotStyle.elementSnapDelayMilliseconds = snapped
            }
        }
    }

    private var screenshotRememberToolBinding: Binding<Bool> {
        Binding {
            appState.settings.screenshotStyle.rememberLastAnnotationTool
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.rememberLastAnnotationTool = value
            }
        }
    }

    private var screenshotDefaultToolBinding: Binding<ScreenshotAnnotationKind> {
        Binding {
            appState.settings.screenshotStyle.defaultAnnotationTool
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.defaultAnnotationTool = value
            }
        }
    }

    private var screenshotRenumberBinding: Binding<Bool> {
        Binding {
            appState.settings.screenshotStyle.renumberNumberedTextOnDelete
        } set: { value in
            appState.updateSettings {
                $0.screenshotStyle.renumberNumberedTextOnDelete = value
            }
        }
    }

    private var rememberScreenshotScreenBinding: Binding<Bool> {
        Binding {
            appState.settings.rememberScreenshotScreen
        } set: { value in
            appState.setRememberScreenshotScreen(value)
        }
    }

    private var recordDurationBinding: Binding<Int> {
        Binding {
            Int(appState.settings.screenRecordSettings.durationSeconds.rounded())
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.durationSeconds = ScreenRecordSettings.clampDuration(Double(value))
            }
        }
    }

    private var recordFPSBinding: Binding<Int> {
        Binding {
            appState.settings.screenRecordSettings.framesPerSecond
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.framesPerSecond = ScreenRecordSettings.clampFPS(value)
            }
        }
    }

    private var recordShowsCursorBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.showsCursor
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.showsCursor = value
            }
        }
    }

    private var recordClickEffectsBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.showClickEffects
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.showClickEffects = value
            }
        }
    }

    private var recordKeyHUDBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.showKeyHUD
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.showKeyHUD = value
            }
        }
    }

    private var recordFormatBinding: Binding<ScreenRecordFileFormat> {
        Binding {
            appState.settings.screenRecordSettings.exportFormat
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.exportFormat = value
            }
        }
    }

    private var recordQualityBinding: Binding<ScreenRecordQuality> {
        Binding {
            appState.settings.screenRecordSettings.quality
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.quality = value
            }
        }
    }

    private var recordAskPathBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.askOutputPathEveryTime
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.askOutputPathEveryTime = value
            }
        }
    }

    private var recordAutoZoomBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.autoZoomEnabled
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.autoZoomEnabled = value
                if value {
                    $0.screenRecordSettings.autoZoomTipDismissed = true
                }
            }
        }
    }

    private var recordAutoZoomIntensityBinding: Binding<ScreenRecordAutoZoomIntensity> {
        Binding {
            appState.settings.screenRecordSettings.autoZoomIntensity
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.autoZoomIntensity = value
            }
        }
    }

    private var recordAutoZoomSensitivityBinding: Binding<ScreenRecordAutoZoomSensitivity> {
        Binding {
            appState.settings.screenRecordSettings.autoZoomSensitivity
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.autoZoomSensitivity = value
            }
        }
    }

    private var recordCountdownBinding: Binding<Bool> {
        Binding {
            appState.settings.screenRecordSettings.countdownEnabled
        } set: { value in
            appState.updateSettings {
                $0.screenRecordSettings.countdownEnabled = value
            }
        }
    }
}

private enum BudgetInputError: LocalizedError {
    case invalid(String)
    case overflow(String)

    var errorDescription: String? {
        switch self {
        case let .invalid(field): return L("\(field)必须是有效的非负整数（仅允许数字和正确的分组符）。", "\(field) must be a valid non-negative integer.")
        case let .overflow(field): return L("\(field)数值过大，已拒绝应用。", "\(field) value is too large and was rejected.")
        }
    }
}

private enum SettingsSection: CaseIterable, Identifiable {
    case general
    case appearance
    case screenshot
    case history
    case recording
    case shortcuts
    case permissions
    case diagnostics

    var id: Self { self }

    var title: String {
        switch self {
        case .general: L("通用", "General")
        case .appearance: L("主题", "Appearance")
        case .screenshot: L("截图", "Screenshot")
        case .history: L("历史与存储", "History & Storage")
        case .recording: L("录屏", "Recording")
        case .shortcuts: L("快捷键", "Shortcuts")
        case .permissions: L("权限", "Permissions")
        case .diagnostics: L("诊断", "Diagnostics")
        }
    }

    var subtitle: String {
        switch self {
        case .general: L("语言、布局、音效与文件保存", "Language, layout, sound feedback, and file saving")
        case .appearance: L("主题配色与面板背景", "Themes and panel backdrop")
        case .screenshot: L("截图样式与标注习惯", "Output style and annotations")
        case .history: L("历史上限、存储与清理", "Limits, storage, and cleanup")
        case .recording: L("录屏参数、声音与运镜", "Parameters, audio, and auto zoom")
        case .shortcuts: L("全局与面板内快捷键", "Global and in-panel shortcuts")
        case .permissions: L("系统权限状态", "System permissions")
        case .diagnostics: L("问题反馈与运行日志", "Feedback and runtime logs")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .screenshot: "camera.viewfinder"
        case .history: "externaldrive"
        case .recording: "record.circle"
        case .shortcuts: "keyboard"
        case .permissions: "hand.raised"
        case .diagnostics: "stethoscope"
        }
    }

    var accentColor: Color {
        switch self {
        case .general: Color.blue
        case .appearance: Color.purple
        case .screenshot: Color.cyan
        case .history: Color.orange
        case .recording: Color.red
        case .shortcuts: Color.teal
        case .permissions: Color.indigo
        case .diagnostics: Color.green
        }
    }
}

/// 侧栏底部的可复制文字：悬停显示复制提示，点击后写入剪贴板（不进入历史）。
private struct SettingsCopyableLabel: View {
    var label: String?
    var value: String
    var accessibilityName: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false
    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 6) {
                if let label {
                    Text(label)
                        .foregroundStyle(PanelDesign.textMuted)
                }
                Text(value)
                    .foregroundStyle(isHovering || didCopy ? PanelDesign.textPrimary : PanelDesign.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Group {
                    if didCopy {
                        Text(L("已复制", "Copied"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PanelDesign.accent)
                    } else {
                        Image(appSymbol: "doc.on.doc", pointSize: 10)
                            .foregroundStyle(PanelDesign.textMuted)
                            .opacity(isHovering ? 1 : 0)
                    }
                }
                .transition(.opacity)
            }
            .font(PanelDesign.utilityFont)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
            .panelHoverSurface(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .onDisappear {
            resetTask?.cancel()
            if isHovering {
                NSCursor.pop()
                isHovering = false
            }
        }
        .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isHovering)
        .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: didCopy)
        .help(L("点击复制", "Click to copy"))
        .accessibilityLabel("\(accessibilityName) \(value)")
        .accessibilityHint(L("点击复制", "Click to copy"))
    }

    private func copy() {
        guard ClipboardCoordinator.shared.writeString(value, policy: .ignore) else { return }
        didCopy = true
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }
}

/// Horizontal strip preview in Settings › Appearance showing the live cropped backdrop,
/// theme scrim readability, and mini clothesline cutout silhouette.
private struct PanelBackdropSettingsPreviewBar: View {
    @ObservedObject var backdropStore: PanelBackdropImageStore
    let settings: PanelBackdropSettings
    let reduceTransparency: Bool
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let scrimAlpha = PanelBackdropPolicy.scrimOpacity(
            intensity: settings.imageIntensity,
            isDark: PanelDesign.isDark,
            reduceTransparency: reduceTransparency
        )
        let showBackdrop = settings.enabled && !reduceTransparency

        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                // Subtle transparency checkerboard representing the desktop behind transparent gaps.
                Canvas { context, canvasSize in
                    let tile: CGFloat = 8
                    let light = PanelDesign.isDark ? Color(white: 0.19) : Color(white: 0.94)
                    let dark = PanelDesign.isDark ? Color(white: 0.14) : Color(white: 0.88)
                    context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(light))
                    var alt = Path()
                    var row = 0
                    for y in stride(from: CGFloat.zero, to: canvasSize.height, by: tile) {
                        var col = 0
                        for x in stride(from: CGFloat.zero, to: canvasSize.width, by: tile) {
                            if (row + col).isMultiple(of: 2) {
                                alt.addRect(CGRect(x: x, y: y, width: tile, height: tile))
                            }
                            col += 1
                        }
                        row += 1
                    }
                    context.fill(alt, with: .color(dark))
                }

                // Mini clothesline rod + toolbar pill + 3 cutout preview cards.
                VStack(spacing: 6) {
                    miniCutout(
                        image: showBackdrop ? backdropStore.previewImage : nil,
                        stripSize: size,
                        scrimColor: PanelDesign.bgElevated,
                        scrimAlpha: scrimAlpha,
                        cornerRadius: 10
                    ) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(PanelDesign.accent)
                                .frame(width: 5, height: 5)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(PanelDesign.textPrimary.opacity(0.65))
                                .frame(width: 62, height: 4)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(PanelDesign.textMuted.opacity(0.5))
                                .frame(width: 22, height: 4)
                        }
                        .padding(.horizontal, 12)
                    }
                    .frame(width: 148, height: 20)

                    Rectangle()
                        .fill(PanelDesign.isDark ? Color.white.opacity(0.32) : Color.black.opacity(0.22))
                        .frame(height: 1.5)
                        .padding(.horizontal, 8)

                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { index in
                            miniCutout(
                                image: showBackdrop ? backdropStore.previewImage : nil,
                                stripSize: size,
                                scrimColor: PanelDesign.cardFill,
                                scrimAlpha: scrimAlpha,
                                cornerRadius: 6
                            ) {
                                VStack(alignment: .leading, spacing: 4) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(PanelDesign.textPrimary.opacity(0.75))
                                        .frame(width: index == 1 ? 74 : 60, height: 5)
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(PanelDesign.textMuted.opacity(0.55))
                                        .frame(width: index == 0 ? 52 : 68, height: 4)
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(PanelDesign.accent.opacity(index == 0 ? 0.85 : 0.35))
                                        .frame(width: 26, height: 3)
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            }
                            .frame(width: 110, height: 54)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .coordinateSpace(name: "PanelBackdropSettingsPreview")
            .onAppear {
                backdropStore.prepareSettingsPreview(size: size, displayScale: displayScale)
            }
            .onChange(of: size) { _, newSize in
                backdropStore.prepareSettingsPreview(size: newSize, displayScale: displayScale)
            }
            .onChange(of: displayScale) { _, newScale in
                backdropStore.prepareSettingsPreview(size: size, displayScale: newScale)
            }
            .onChange(of: settings) { _, _ in
                backdropStore.prepareSettingsPreview(size: size, displayScale: displayScale)
            }
        }
        .frame(height: 104)
        .clipShape(shape)
        .overlay(shape.stroke(PanelDesign.hairline, lineWidth: 1))
    }

    private func miniCutout<Content: View>(
        image: NSImage?,
        stripSize: CGSize,
        scrimColor: Color,
        scrimAlpha: Double,
        cornerRadius: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let panelSize = stripSize
        return content()
            .background {
                ZStack {
                    if let image, panelSize.width > 0, panelSize.height > 0 {
                        Color.clear
                            .overlay {
                                Image(nsImage: image)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: panelSize.width, height: panelSize.height)
                                    .visualEffect { content, proxy in
                                        let frame = proxy.frame(in: .named("PanelBackdropSettingsPreview"))
                                        return content.offset(
                                            x: panelSize.width * 0.5 - frame.midX,
                                            y: panelSize.height * 0.5 - frame.midY
                                        )
                                    }
                            }
                        ViewportBackdropColor.solid(scrimColor).opacity(scrimAlpha)
                    } else {
                        ViewportBackdropColor.solid(scrimColor)
                    }
                }
                .clipShape(shape)
            }
            .overlay(shape.stroke(PanelDesign.hairline, lineWidth: 0.75))
            .shadow(color: Color.black.opacity(0.18), radius: 3, x: 0, y: 1.5)
    }
}
