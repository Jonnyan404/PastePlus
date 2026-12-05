import AppKit
import PastePlusCore
import SwiftUI

struct HistoryPanelView: View {
    @ObservedObject var appState: AppState
    var onPaste: (ClipboardRecord) -> Void
    var onPasteDerived: (ClipboardRecord) -> Void
    var onViewTodos: () -> Void
    var onOpenCollage: () -> Void
    /// 打开设置。没有菜单栏图标的用户只能从这里进入设置。
    var onOpenSettings: () -> Void
    var onClose: () -> Void
    var onAutoHideSuspensionChange: (Bool) -> Void

    @ObservedObject private var theme = PanelThemeController.shared
    @ObservedObject private var backdropStore = PanelBackdropImageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isPanelVisible) private var isPanelVisible

    private var usesCustomBackdrop: Bool {
        backdropStore.isActive && !reduceTransparency
    }

    @StateObject private var model: HistoryPanelViewModel

    init(
        appState: AppState,
        onPaste: @escaping (ClipboardRecord) -> Void,
        onPasteDerived: @escaping (ClipboardRecord) -> Void,
        onViewTodos: @escaping () -> Void,
        onOpenCollage: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void = {},
        onClose: @escaping () -> Void,
        onAutoHideSuspensionChange: @escaping (Bool) -> Void
    ) {
        self.appState = appState
        self.onPaste = onPaste
        self.onPasteDerived = onPasteDerived
        self.onViewTodos = onViewTodos
        self.onOpenCollage = onOpenCollage
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
        self.onAutoHideSuspensionChange = onAutoHideSuspensionChange
        _model = StateObject(wrappedValue: HistoryPanelViewModel(
            appState: appState,
            onPaste: onPaste,
            onPasteDerived: onPasteDerived,
            onViewTodos: onViewTodos,
            onClose: onClose,
            onAutoHideSuspensionChange: onAutoHideSuspensionChange
        ))
    }

    var body: some View {
        let _ = theme.revision
        panelDisappearance
    }

    // MARK: - body 分段
    //
    // 这个 body 原先是一个表达式里串联的三十多个修饰符。Swift 6.2 的约束求解器在这种
    // 规模下会报 `unable to type-check this expression in reasonable time`，因此按语义
    // 切成若干段（每段不超过十个修饰符）。修饰符的应用顺序与拆分前逐条一致，渲染结果不变。

    /// 收尾：调试注入与视图消失清理。
    private var panelDisappearance: some View {
        panelDataChanges
            #if PASTEPLUS_DEBUG_TOOLS
            .onReceive(appState.debugUIControl.$historyCommand, perform: handleDebugHistoryCommand)
            .debugAutomationIdentifier(AccessibilityIdentifiers.historyPanel)
            #endif
            .onDisappear {
                model.cancelPendingSearch()
                onAutoHideSuspensionChange(false)
            }
    }

    /// 数据变更：删除确认、资料换代与自动收起挂起。
    private var panelDataChanges: some View {
        panelSelectionChanges
            .onChange(of: model.deleteConfirmation != nil) {
                updateAutoHideSuspension()
            }
            .onChange(of: appState.records) {
                model.rebuildDisplayedRecords()
                model.ensureValidSelection()
            }
            .onChange(of: appState.todos) { model.sourceDataChanged() }
            .onChange(of: appState.qrCodes) { model.sourceDataChanged() }
            .onChange(of: appState.historyRevision) { model.reloadFolderMembers() }
            .onChange(of: model.openFolderID) { updateAutoHideSuspension() }
            .onChange(of: isPanelVisible) {
                // 面板收起时网格气泡跟着关掉，不留在屏幕上。
                if !isPanelVisible { model.closeFolder() }
            }
            .onChange(of: appState.groups) {
                model.rebuildDisplayedRecords()
                model.ensureValidSelection()
            }
    }

    /// 查询与选中变化：筛选、搜索、结果换代与检查器。
    private var panelSelectionChanges: some View {
        panelLifecycle
            .onChange(of: model.selectedFilter) {
                appState.rememberHistoryTab(model.selectedFilter)
                model.closeFolder()
                if !model.canMultiSelect { model.exitMultiSelect() }
                model.requestDatabasePage()
            }
            .onChange(of: model.searchText) {
                model.scheduleSearchDebounce()
            }
            .onChange(of: model.debouncedSearchText) {
                model.requestDatabasePage()
            }
            .onChange(of: appState.loadedHistoryQuery) {
                // 结果换代整体放进一个动画事务：留下的卡片滑到新位置，增删的卡片淡入淡出。
                withAnimation(reduceMotion ? nil : PanelDesign.panelAnimation) {
                    model.resetResults()
                }
            }
            .onChange(of: model.selectedItemID) {
                // Only refresh inspector fields when the side panel is open.
                if let mode = model.inspectorMode, !mode.isGroupEditor {
                    model.resetInspectorForms()
                }
            }
            .onChange(of: model.inspectorMode) {
                // Keep the drawer alive while its date picker, menu, or text editor is active.
                updateAutoHideSuspension()
            }
    }

    /// 首屏装载、展示换代与标签页切换。
    private var panelLifecycle: some View {
        panelAnimations
            .onAppear {
                if let pendingTab = appState.consumePendingHistoryTab() {
                    model.resetForPresentation(requestedTab: pendingTab)
                } else {
                    model.rebuildDisplayedRecords()
                    model.requestDatabasePage()
                    if model.selectedItemID == nil {
                        model.selectFirstRecord()
                    }
                }
                appState.rememberHistoryTab(model.selectedFilter)
            }
            .onChange(of: appState.historyPresentationID) {
                model.resetForPresentation(requestedTab: appState.consumePendingHistoryTab())
            }
            .onChange(of: appState.historyTabRequestID) {
                if let tab = appState.consumeRequestedHistoryTab() {
                    model.applyRequestedTab(tab)
                }
            }
            .onChange(of: appState.settings.historyTabs) {
                model.syncSelectedFilterWithSettings()
            }
    }

    /// 动画事务。
    private var panelAnimations: some View {
        panelChrome
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: model.deleteConfirmation != nil)
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: model.inspectorMode)
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: model.feedback)
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: appState.clipboardFeedback)
    }

    /// 面板底色、配色、键盘事件与两层浮层（横幅、删除确认）。
    private var panelChrome: some View {
        panelLayout
            .premiumPanelBackground()
            .appColorScheme()
            .background(KeyboardHandlingView(onKeyDown: handleKey))
            .overlay(alignment: .bottom) {
                if let clipboardFeedback = appState.clipboardFeedback {
                    clipboardFeedbackBanner(clipboardFeedback)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let feedback = model.feedback {
                    feedbackBanner(feedback)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .overlay {
                if model.deleteConfirmation != nil {
                    HistoryDeleteConfirmationScrim {
                        HistoryDeleteConfirmationDialog(
                            state: Binding(
                                get: { model.deleteConfirmation ?? HistoryDeleteConfirmation(scope: .all, scopeTitle: "") },
                                set: { model.deleteConfirmation = $0 }
                            ),
                            countMatching: appState.historyDeletionCount,
                            onCancel: model.cancelDeleteConfirmation,
                            onConfirm: model.performDelete
                        )
                    }
                }
            }
    }

    /// 几何布局与背景铺底。
    private var panelLayout: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header
                    .frame(height: HistoryPanelLayout.headerHeight)
                Rectangle().fill(PanelDesign.hairline).frame(height: 1)
                HStack(spacing: 0) {
                    historyRail(height: HistoryPanelLayout.bodyHeight(totalHeight: geometry.size.height))
                        .id(theme.theme)
                    if model.inspectorMode != nil {
                        Rectangle().fill(PanelDesign.hairline).frame(width: 1)
                        inspector
                            .frame(width: model.inspectorMode?.isGroupEditor == true ? 380 : 480)
                            .id(theme.theme)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .frame(
                    height: HistoryPanelLayout.bodyHeight(totalHeight: geometry.size.height),
                    alignment: .top
                )
                .clipped()
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .background {
                if usesCustomBackdrop, let image = backdropStore.cachedImage {
                    let scrimOpacity = PanelBackdropPolicy.cardBarPanelScrimOpacity(
                        intensity: backdropStore.settings.imageIntensity,
                        isDark: PanelDesign.isDark,
                        reduceTransparency: reduceTransparency
                    )
                    ZStack {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                        ViewportBackdropColor.solid(PanelDesign.bgBase)
                            .opacity(scrimOpacity)
                    }
                    .clipShape(PanelChromeShape(role: .panel))
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                backdropStore.prepare(viewportSize: geometry.size, displayScale: displayScale)
            }
            .onChange(of: geometry.size) { _, newSize in
                backdropStore.prepare(viewportSize: newSize, displayScale: displayScale)
            }
            .onChange(of: displayScale) { _, newScale in
                backdropStore.prepare(viewportSize: geometry.size, displayScale: newScale)
            }
            .onChange(of: isPanelVisible) { _, visible in
                if visible {
                    backdropStore.prepare(viewportSize: geometry.size, displayScale: displayScale)
                }
            }
            .onChange(of: appState.settings.panelBackdrop) { _, _ in
                backdropStore.prepare(viewportSize: geometry.size, displayScale: displayScale)
            }
        }
    }

    #if PASTEPLUS_DEBUG_TOOLS
    private func handleDebugHistoryCommand(_ command: DebugUIControl.HistoryCommand?) {
        guard let command else { return }
        appState.debugUIControl.consumeHistoryCommand(command)
        if command.closeFolder {
            model.closeFolder()
        }
        if let filter = command.filter {
            model.selectedFilter = filter
        }
        if let enter = command.enterMultiSelect {
            if enter {
                model.enterMultiSelect()
                if let count = command.multiSelectCount, count > 0 {
                    let records = Array(appState.records.prefix(count))
                    for rec in records {
                        if !model.multiSelection.contains(rec.id) {
                            model.multiSelection.append(rec.id)
                            model.multiSelectedRecords[rec.id] = rec
                        }
                    }
                }
            } else {
                model.exitMultiSelect()
            }
        }
        if let folderName = command.openFolderName {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                if let group = appState.groups.first(where: { $0.group.name == folderName })?.group {
                    model.openFolder(group.id, anchor: .group(group.id))
                }
            }
        }
    }
    #endif

    private var header: some View {
        HStack(spacing: 12) {
            if model.isMultiSelecting {
                multiSelectBar
            } else {
                standardHeaderContent
            }
        }
        .padding(.horizontal, PanelUI.headerHorizontalPadding)
        // 顶栏高度由外层固定，背景要铺满整条，否则上下会露出面板底色。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.panelCompactToolbar, true)
        .background {
            if usesCustomBackdrop {
                ViewportBackdropColor.solid(PanelDesign.bgElevated)
                    .opacity(
                        PanelBackdropPolicy.scrimOpacity(
                            intensity: backdropStore.settings.imageIntensity,
                            isDark: PanelDesign.isDark,
                            reduceTransparency: reduceTransparency
                        )
                    )
            } else {
                PanelBackdrop(level: .elevated)
            }
        }
    }

    /// 多选模式的操作条。
    private var multiSelectBar: some View {
        HStack(spacing: 12) {
            Label(L("已选 \(model.multiSelection.count) 条", "\(model.multiSelection.count) selected"), appSymbol: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PanelDesign.textPrimary)
                .lineLimit(1)

            Text(L("单击勾选，⇧ 点击连选", "Click to select, ⇧-click for range"))
                .font(.system(size: 11))
                .foregroundStyle(PanelDesign.textMuted)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                HistoryMenuPopup.show(model.addToGroupEntries(for: model.multiSelection))
            } label: {
                Label(L("收藏到", "Add to…"), appSymbol: "folder")
            }
            .buttonStyle(CapsuleActionButtonStyle())
            .disabled(model.multiSelection.isEmpty)

            Button {
                model.beginNewGroupFromSelection()
            } label: {
                Label(L("新建收藏夹", "New Collection"), appSymbol: "folder.badge.plus")
            }
            .buttonStyle(CapsuleActionButtonStyle())
            .disabled(model.multiSelection.isEmpty)

            Button {
                model.favoriteMultiSelection()
            } label: {
                Label(model.multiSelectionFavoritesAll ? L("收藏", "Favorite") : L("取消收藏", "Unfavorite"), appSymbol: model.multiSelectionFavoritesAll ? "star" : "star.slash")
            }
            .buttonStyle(CapsuleActionButtonStyle())
            .disabled(model.multiSelection.isEmpty)

            Button(role: .destructive) {
                model.deleteMultiSelection()
            } label: {
                Label(model.isConfirmingMultiDelete ? L("确认删除 \(model.multiSelection.count) 条", "Delete \(model.multiSelection.count)") : L("删除", "Delete"), appSymbol: "trash")
                    .foregroundStyle(PanelDesign.danger)
            }
            .buttonStyle(CapsuleActionButtonStyle())
            .disabled(model.multiSelection.isEmpty)

            Button(L("完成", "Done")) {
                model.exitMultiSelect()
            }
            .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
            .help(L("退出多选（Esc）", "Exit multi-select (Esc)"))
        }
    }

    @ViewBuilder
    private var standardHeaderContent: some View {
        PanelToolbarIconButton(systemName: "arrow.clockwise", helpText: L("回到最新记录", "Back to Latest")) {
            model.returnToLatest()
        }

        PanelSearchField(
            placeholder: L("搜索内容或来源应用", "Search content or source app"),
            text: $model.searchText,
            focusRequestID: model.searchFocusRequestID,
            onSubmit: model.pasteSelectedRecord,
            onFocusChange: { model.isSearchFocused = $0 }
        )

        HStack(spacing: PanelDesign.spacingS) {
            ForEach(model.visibleFilters) { filter in
                PanelFilterButton(
                    title: filter.title,
                    tint: filter.tint,
                    isSelected: model.selectedFilter == filter
                ) {
                    model.selectedFilter = filter
                }
            }
        }

        Spacer(minLength: 8)

        if let collecting = appState.collectingGroupID.flatMap(appState.group(id:)) {
            GroupCollectingChip(group: collecting) {
                appState.stopCollecting()
                model.showFeedback(.groupCollectingStopped(collecting.name))
            }
        }

        PanelStatusChip(
            text: model.itemCountText,
            systemImage: "clock.arrow.circlepath"
        )

        if model.selectedFilter == .image {
            Button {
                onOpenCollage()
            } label: {
                Label(L("拼图", "Collage"), appSymbol: "rectangle.grid.2x2")
            }
            .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
            .help(L("打开拼图窗口", "Open Collage Window"))
        }

        PanelToolbarIconButton(systemName: "checklist", helpText: L("将当前记录转为待办", "Convert to Todo")) {
            model.openInspector(.todo)
        }
        .disabled(model.selectedRecord == nil)

        PanelToolbarIconButton(
            systemName: model.selectedRecord?.isFavorite == true ? "star.fill" : "star",
            helpText: model.selectedRecord?.isFavorite == true
                ? L("取消收藏（\(appState.settings.favoriteHotKey.displayString)）", "Unfavorite (\(appState.settings.favoriteHotKey.displayString))")
                : L("收藏（\(appState.settings.favoriteHotKey.displayString)）", "Favorite (\(appState.settings.favoriteHotKey.displayString))"),
            foreground: model.selectedRecord?.isFavorite == true ? PanelDesign.warning : nil
        ) {
            if let selectedRecord = model.selectedRecord { model.toggleFavorite(selectedRecord) }
        }
        .disabled(model.selectedRecord == nil)

        PanelToolbarIconButton(
            systemName: "pin.fill",
            helpText: L("贴图到屏幕（\(appState.settings.pinHotKey.displayString)）", "Pin to Screen (\(appState.settings.pinHotKey.displayString))")
        ) {
            pinSelectedRecord()
        }
        .disabled(model.selectedRecord == nil)

        PanelToolbarIconButton(systemName: "qrcode", helpText: L("将当前记录转为二维码", "Convert to QR Code")) {
            model.openInspector(.qrCode)
        }
        .disabled(model.selectedQRCodeDefaultContent == nil)

        PanelToolbarIconButton(systemName: "folder", helpText: L("收藏到收藏夹（⌘G 新建收藏夹）", "Add to Collection (⌘G New Collection)")) {
            if let record = model.selectedRecord {
                HistoryMenuPopup.show(model.addToGroupEntries(for: [record.id]))
            }
        }
        .disabled(model.selectedRecord == nil)

        PanelToolbarIconButton(systemName: "checkmark.circle", helpText: L("多选（⌘ 或 ⇧ 点击卡片也可以）", "Multi-select (or ⌘/⇧-click cards)")) {
            model.enterMultiSelect()
        }
        .disabled(!model.canMultiSelect || model.displayedItems.allSatisfy { $0.record == nil })

        Menu {
            if let selectedItem = model.selectedItem {
                HistoryMenuContent(entries: model.menuEntries(for: selectedItem))
            }
        } label: {
            AppIcon(
                systemName: "ellipsis",
                size: .custom(pointSize: 13, containerSize: PanelDesign.toolbarIconSize - 4, corner: PanelDesign.radius),
                style: .plain,
                foregroundColor: PanelDesign.textMuted
            )
        }
        .menuStyle(.borderlessButton)
        .help(L("更多操作", "More Actions"))
        .accessibilityLabel(L("更多操作", "More Actions"))

        if model.selectedFilter.showsHistoryRecords {
            PanelToolbarIconButton(systemName: "trash", helpText: L("删除当前分类的记录", "Delete Items in Current Filter"), action: model.requestDeleteConfirmation)
        }

        PanelToolbarIconButton(systemName: "gearshape", helpText: L("打开设置", "Open Settings"), action: onOpenSettings)

        PanelToolbarIconButton(systemName: "xmark", helpText: L("关闭复制面板", "Close History Panel"), action: onClose)
    }

    private func historyRail(height: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                if model.displayedItems.isEmpty {
                    let empty = model.selectedFilter.emptyState(isSearching: !model.searchText.isEmpty)
                    PanelEmptyState(
                        systemName: empty.symbol,
                        title: empty.title,
                        detail: empty.detail,
                        minHeight: max(120, height - 24)
                    )
                    .frame(width: 360)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                } else {
                    LazyHStack(spacing: PanelDesign.spacingM) {
                        ForEach(model.displayedItems) { item in
                            HistoryCard(
                                item: item,
                                isSelected: model.selectedItemID == item.id,
                                groupColors: item.record.flatMap { model.displayedGroupColors[$0.id] } ?? [],
                                checkState: model.isMultiSelecting && item.record != nil ? model.isChecked(item) : nil,
                                isFolderOpen: model.openFolderID != nil && item.groupSummary?.id == model.openFolderID
                            )
                                .frame(
                                    width: HistoryPanelLayout.cardWidth,
                                    height: HistoryPanelLayout.cardHeight
                                )
                                .popover(isPresented: folderPresented(item), arrowEdge: folderArrowEdge) {
                                    if let summary = model.openFolderSummary {
                                        FolderGridPopover(grid: model.folderGrid, appState: appState, summary: summary)
                                    }
                                }
                                .id(item.id)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    model.selectedItemID = item.id
                                    model.activate(item)
                                }
                                .onTapGesture {
                                    // ⌘ / ⇧ 点击进入多选，读取点击这一刻的修饰键。
                                    model.handleClick(
                                        item,
                                        modifiers: NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
                                    )
                                }
                                .contextMenu {
                                    if !model.isMultiSelecting {
                                        HistoryMenuContent(entries: model.menuEntries(for: item))
                                    }
                                }
                                .onAppear {
                                    if item.id == model.displayedItems.last?.id {
                                        Task { await appState.loadMoreHistoryPage() }
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, HistoryPanelLayout.railVerticalPadding)
                }
            }
            .background {
                if usesCustomBackdrop {
                    Color.clear
                } else {
                    PanelBackdrop(level: .base)
                }
            }
            .onChange(of: model.resultsRevision) {
                // 新结果从头开始看；首项没变时选中不会变化，也要回到起点。
                guard let first = model.displayedItems.first?.id else { return }
                withAnimation(reduceMotion ? nil : PanelDesign.panelAnimation) {
                    proxy.scrollTo(first, anchor: .center)
                }
            }
            .onChange(of: model.selectedItemID) {
                guard let selectedItemID = model.selectedItemID else {
                    return
                }
                // Keyboard nav fires this often — keep scroll cheap (no spring animation).
                if reduceMotion {
                    proxy.scrollTo(selectedItemID, anchor: .center)
                } else {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(selectedItemID, anchor: .center)
                    }
                }
            }
        }
    }

    /// 收藏夹网格气泡：面板贴在底部时向上弹出，贴在顶部时向下。
    private var folderArrowEdge: Edge {
        appState.settings.historyPanelPlacement.edge == .top ? .bottom : .top
    }

    private func folderPresented(_ item: HistoryPanelItem) -> Binding<Bool> {
        Binding(
            get: { model.isFolderAnchor(item) },
            set: { presented in if !presented { model.closeFolder() } }
        )
    }

    /// 转换浮层、删除确认、收藏夹网格打开期间不自动收起面板：
    /// 网格气泡是单独的窗口，它拿到焦点时面板会失去焦点。
    private func updateAutoHideSuspension() {
        onAutoHideSuspensionChange(
            model.inspectorMode != nil || model.deleteConfirmation != nil || model.openFolderID != nil
        )
    }

    @ViewBuilder
    private var inspector: some View {
        if model.inspectorMode?.isGroupEditor == true {
            GroupEditorPanel(model: model)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(PanelDesign.inspectorFill)
        } else {
            HistoryInspectorPanel(model: model)
        }
    }

    private func feedbackBanner(_ feedback: HistoryFeedback) -> some View {
        PanelFeedbackBanner(
            message: feedback.message,
            systemImage: feedback.systemImage,
            tint: feedback.tint,
            actionTitle: feedbackActionTitle(feedback),
            action: feedbackAction(feedback),
            dismiss: { model.feedback = nil }
        )
    }

    private func feedbackActionTitle(_ feedback: HistoryFeedback) -> String? {
        switch feedback {
        case .todoCreated:
            return L("查看待办", "View Todos")
        case .groupExported:
            return L("在 Finder 中显示", "Show in Finder")
        default:
            return nil
        }
    }

    private func feedbackAction(_ feedback: HistoryFeedback) -> (() -> Void)? {
        switch feedback {
        case .todoCreated:
            return onViewTodos
        case .groupExported(_, let directoryPath, let markdownPath, _, _):
            return {
                AppState.revealExportedMarkdown(markdownPath: markdownPath, directoryPath: directoryPath)
            }
        default:
            return nil
        }
    }

    private func clipboardFeedbackBanner(_ feedback: ClipboardIngestionFeedback) -> some View {
        PanelFeedbackBanner(
            message: feedback.message,
            systemImage: "exclamationmark.triangle.fill",
            tint: PanelDesign.warning,
            dismiss: { appState.dismissClipboardFeedback(id: feedback.id) }
        )
    }

    private func pinSelectedRecord() {
        guard let selectedRecord = model.selectedRecord else {
            model.showFeedback(.pinFailed)
            return
        }
        if HistoryPinSupport.pin(selectedRecord) {
            onClose()
        } else {
            model.showFeedback(.pinFailed)
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if let handled = model.handleDeleteConfirmationKey(event) { return handled }
        if appState.settings.favoriteHotKey.matches(event),
           !event.isEditingText || model.isSearchFocused,
           !PanelEventRouting.hasMarkedText(in: event.window) {
            if !event.isARepeat, let selectedRecord = model.selectedRecord {
                model.toggleFavorite(selectedRecord)
            }
            return true
        }
        // Configurable pin hotkey (default ⌘P) — pin selected item and close panel.
        if appState.settings.pinHotKey.matches(event), !event.isEditingText || model.isSearchFocused {
            pinSelectedRecord()
            return true
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command) {
            switch event.keyCode {
            case 3:
                model.searchFocusRequestID &+= 1
                return true
            case 18, 19, 20, 21, 23, 22, 26:
                return model.selectShortcutTab(keyCode: event.keyCode)
            case 45:
                model.openInspector(.todo)
                return true
            case 5:
                // ⌘G：用当前记录或勾选的记录新建收藏夹。正在收藏夹浮层里输入时不重开。
                guard !event.isEditingText || model.isSearchFocused else { return false }
                model.beginNewGroupFromSelection()
                return true
            case 51:
                // 在收藏夹名称、待办标题里输入时，⌘⌫ 交给输入框。
                guard !event.isEditingText || model.isSearchFocused else { return false }
                if model.isMultiSelecting {
                    model.deleteMultiSelection()
                    return true
                }
                return model.deleteSelectedItem()
            default:
                break
            }
        }

        if event.keyCode == 53 {
            if model.inspectorMode != nil {
                model.inspectorMode = nil
            } else if model.isMultiSelecting {
                model.exitMultiSelect()
            } else if model.openFolderID != nil {
                model.closeFolder()
            } else if !model.searchText.isEmpty || !model.debouncedSearchText.isEmpty {
                model.clearSearch(immediate: true)
            } else {
                onClose()
            }
            return true
        }

        if event.keyCode == 48, !event.isEditingText || model.isSearchFocused {
            model.cycleFilter(by: modifiers.contains(.shift) ? -1 : 1)
            return true
        }

        if event.isEditingText {
            guard model.isSearchFocused else {
                return false
            }
            switch event.keyCode {
            case 123, 126:
                model.moveSelection(by: -1)
                return true
            case 124, 125:
                model.moveSelection(by: 1)
                return true
            default:
                return false
            }
        }

        switch event.keyCode {
        case 123, 126:
            model.moveSelection(by: -1)
            return true
        case 124, 125:
            model.moveSelection(by: 1)
            return true
        case 36:
            model.pasteSelectedRecord()
            return model.selectedItem != nil
        case 49:
            // 空格：展开收起收藏夹，多选模式下勾选。
            guard let item = model.selectedItem else { return false }
            if model.isMultiSelecting, let record = item.record {
                model.toggleChecked(record, itemID: item.id)
                return true
            }
            guard let summary = item.groupSummary else { return false }
            model.toggleFolder(summary.id)
            return true
        default:
            return false
        }
    }
}




/// 应用定位和图标读取可能触发系统服务，统一在后台串行处理。

private struct HistoryCard: View {
    var item: HistoryPanelItem
    var isSelected: Bool
    var groupColors: [Int] = []
    /// 多选模式下的勾选状态，不在多选模式时为空。
    var checkState: Bool?
    /// 收藏夹卡片的网格是否打开。
    var isFolderOpen = false

    @State private var isHovering = false
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    @ObservedObject private var backdropStore = PanelBackdropImageStore.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var themeRevision: UInt { themeController.revision }

    /// When the clipboard text is a color value, tint the card with that color.
    private var colorInfo: HistoryRecordColorInfo? {
        item.colorInfo
    }

    private var isColorCard: Bool { colorInfo != nil }
    private var isHighlighted: Bool { isSelected || checkState == true }

    var body: some View {
        let _ = themeRevision
        HStack(spacing: 0) {
            PanelAccentRail(
                tint: isColorCard
                    ? (colorInfo?.ink.opacity(0.75) ?? PanelDesign.textPrimary)
                    : item.panelTint.opacity(isHovering ? 1 : 0.64),
                isSelected: isHighlighted
            )

            HistoryItemCardContent(item: item, colorInfo: colorInfo)
                .environment(\.historyGroupExpanded, isFolderOpen)
        }
        .overlay(alignment: .top) {
            GroupMembershipStripe(colorIndexes: groupColors)
                .padding(.horizontal, 12)
                .padding(.top, 3)
        }
        .overlay(alignment: .topTrailing) {
            if let checkState {
                MultiSelectCheckmark(isChecked: checkState)
                    .padding(8)
            }
        }
        .background(cardBackground)
        .clipShape(PanelChromeShape(role: .card))
        .overlay(
            PanelChromeBorder(
                role: .card,
                color: borderColor,
                calibrationColor: isHighlighted ? PanelDesign.accentSecondary : borderColor,
                lineWidth: isHighlighted ? PanelDesign.selectionBorderWidth : 1
            )
        )
        .shadow(
            color: PanelDesign.cardShadow(isSelected: isHighlighted),
            radius: PanelDesign.usesHardShadow ? 0 : (isHighlighted ? 10 : 6),
            x: PanelDesign.usesHardShadow ? 3 : 0,
            y: 3
        )
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityHint(item.accessibilityHint)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var cardBackground: some View {
        if let colorInfo {
            // Solid swatch; slight darken when selected so the accent border still reads.
            ZStack {
                colorInfo.fill
                if isHighlighted {
                    PanelDesign.accent.opacity(0.12)
                }
            }
        } else if backdropStore.isActive && !reduceTransparency {
            ZStack {
                ViewportBackdropColor.solid(PanelDesign.cardFill)
                    .opacity(
                        PanelBackdropPolicy.cardBarCardScrimOpacity(
                            intensity: backdropStore.settings.imageIntensity,
                            isDark: PanelDesign.isDark,
                            reduceTransparency: reduceTransparency
                        )
                    )
                if isHighlighted {
                    PanelDesign.accent.opacity(0.08)
                }
            }
        } else {
            PanelSurfaceFill(
                role: .card,
                color: isHighlighted ? PanelDesign.selectedFill : PanelDesign.cardFill,
                glassLayer: .content
            )
        }
    }

    private var borderColor: Color {
        if isHighlighted {
            return PanelDesign.accent
        }
        if let summary = item.groupSummary {
            return ClipboardGroupColors.color(summary.group.colorIndex).opacity(isHovering ? 0.8 : 0.5)
        }
        if let colorInfo {
            return isHovering ? colorInfo.ink.opacity(0.55) : colorInfo.ink.opacity(0.28)
        }
        return isHovering ? PanelDesign.accent.opacity(0.40) : PanelDesign.hairline
    }
}
