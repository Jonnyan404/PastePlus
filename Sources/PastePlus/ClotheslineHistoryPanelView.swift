import AppKit
import PastePlusCore
import SwiftUI

/// 晾衣架形态的历史面板。
///
/// 与标准卡片栏共用 `HistoryPanelViewModel`，差异只在排版：
/// 背景完全透明，一根横杆贯穿屏幕，每条复制记录是夹在杆上的一张小卡片。
/// 顶部悬浮一条工具条，平时只显示搜索框和条数，鼠标靠近时展开完整操作。
struct ClotheslineHistoryPanelView: View {
    @ObservedObject var appState: AppState
    var onPaste: (ClipboardRecord) -> Void
    var onPasteDerived: (ClipboardRecord) -> Void
    var onViewTodos: () -> Void
    var onOpenCollage: () -> Void
    /// 打开设置。没有菜单栏图标的用户只能从这里进入设置。
    var onOpenSettings: () -> Void
    var onClose: () -> Void
    var onAutoHideSuspensionChange: (Bool) -> Void
    /// 降级粘贴找不到落点目标时的兜底目标（面板打开前的前台应用）。
    var onResolveFallbackPasteTarget: (() -> NSRunningApplication?)?
    /// 拖拽期间调整窗口行为：面板需要让出鼠标命中，否则会抢走下层 App 的 drop 目标。
    var onDragWindowStateChange: ((Bool) -> Void)?
    /// 注册拖拽复原逻辑，供面板隐藏或形态切换时强制结束拖拽。
    var onRegisterDragRecovery: ((@escaping () -> Void) -> Void)?
    @ObservedObject private var theme = PanelThemeController.shared
    @ObservedObject private var backdropStore = PanelBackdropImageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isPanelVisible) private var isPanelVisible

    @StateObject private var model: HistoryPanelViewModel
    @State private var isToolbarExpanded = false
    /// 工具条自动收起的延时任务。鼠标离开后稍等片刻再收起，避免手抖就闪烁。
    @State private var collapseTask: Task<Void, Never>?
    /// 拖拽状态。提到可观察对象，面板隐藏时才能被外部强制复位。
    @StateObject private var dragState = ClotheslineDragState()
    /// 已经播放完入场动画的那一次面板展示。
    @State private var introEndedPresentation = -1
    @State private var introTask: Task<Void, Never>?
    /// 是否正在请求下一页，避免卡片反复出现时重复请求。
    @State private var isLoadingMore = false
    /// 命中区域登记表，供宿主视图在 AppKit 层做命中测试。
    let hitRegionStore: ClotheslineHitRegionStore

    init(
        appState: AppState,
        onPaste: @escaping (ClipboardRecord) -> Void,
        onPasteDerived: @escaping (ClipboardRecord) -> Void,
        onViewTodos: @escaping () -> Void,
        onOpenCollage: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void = {},
        onClose: @escaping () -> Void,
        onAutoHideSuspensionChange: @escaping (Bool) -> Void,
        onResolveFallbackPasteTarget: (() -> NSRunningApplication?)? = nil,
        onDragWindowStateChange: ((Bool) -> Void)? = nil,
        onRegisterDragRecovery: ((@escaping () -> Void) -> Void)? = nil,
        hitRegionStore: ClotheslineHitRegionStore = ClotheslineHitRegionStore()
    ) {
        self.appState = appState
        self.onPaste = onPaste
        self.onPasteDerived = onPasteDerived
        self.onViewTodos = onViewTodos
        self.onOpenCollage = onOpenCollage
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
        self.onAutoHideSuspensionChange = onAutoHideSuspensionChange
        self.onResolveFallbackPasteTarget = onResolveFallbackPasteTarget
        self.onDragWindowStateChange = onDragWindowStateChange
        self.onRegisterDragRecovery = onRegisterDragRecovery
        self.hitRegionStore = hitRegionStore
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
        panelDataChanges
    }

    // MARK: - body 分段
    //
    // 下面几个计算属性原先是同一个表达式里串联的三十多个修饰符。Swift 6.2 的约束求解器
    // 在这种规模下会报 `unable to type-check this expression in reasonable time`，
    // 因此按语义切成若干段（每段不超过十个修饰符）。
    // 修饰符的应用顺序与拆分前逐条一致，渲染结果不变。

    /// 视觉修饰：拖拽淡出、配色、背景与动画。
    private var panelVisual: some View {
        panelLayout
            // 拖拽期间面板淡出，让用户看清并命中下层应用。
            .opacity(dragState.isDragging ? 0.25 : 1)
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: dragState.isDragging)
            // 晾衣架形态不使用 premiumPanelBackground，背景保持真透明，
            // 透出下层应用。窗口本身已经是 clear 底且 isOpaque = false。
            .background(Color.clear)
            .appColorScheme()
            .background(KeyboardHandlingView(onKeyDown: handleKey))
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: model.inspectorMode)
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: model.deleteConfirmation != nil)
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: model.feedback)
            .animation(reduceMotion ? nil : PanelDesign.panelAnimation, value: appState.clipboardFeedback)
    }

    /// 首屏装载与展示换代。
    private var panelLifecycle: some View {
        panelVisual
            .onAppear {
                if let pendingTab = appState.consumePendingHistoryTab() {
                    model.resumeForPresentation(requestedTab: pendingTab)
                } else {
                    model.rebuildDisplayedRecords()
                    model.requestDatabasePage()
                    if model.selectedItemID == nil {
                        model.selectFirstRecord()
                    }
                }
                appState.rememberHistoryTab(model.selectedFilter)
                // 首次创建时还没有展示换代，搜索框要在这里主动聚焦；下一轮再请求，等它挂进窗口。
                Task { @MainActor in
                    model.searchFocusRequestID &+= 1
                }
                scheduleIntroEnd()
            }
            .onChange(of: appState.historyPresentationID) {
                model.resumeForPresentation(requestedTab: appState.consumePendingHistoryTab())
                setToolbarExpanded(false, animated: false)
                scheduleIntroEnd()
            }
            .onChange(of: appState.historyTabRequestID) {
                if let tab = appState.consumeRequestedHistoryTab() {
                    model.applyRequestedTab(tab)
                }
            }
            .onChange(of: appState.settings.historyTabs) {
                model.syncSelectedFilterWithSettings()
            }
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
    }

    /// 选中项、检查器与多选状态的联动。
    private var panelSelectionChanges: some View {
        panelLifecycle
            .onChange(of: appState.loadedHistoryQuery) {
                // 结果换代整体放进一个动画事务：留下的卡片滑到新位置，增删的卡片淡入淡出。
                withAnimation(reduceMotion ? nil : PanelDesign.panelAnimation) {
                    model.resetResults()
                }
            }
            .onChange(of: model.selectedItemID) {
                if let mode = model.inspectorMode, !mode.isGroupEditor {
                    model.resetInspectorForms()
                }
            }
            .onChange(of: model.inspectorMode) {
                updateAutoHideSuspension()
                if model.inspectorMode != nil { setToolbarExpanded(true) }
            }
            .onChange(of: model.deleteConfirmation != nil) {
                updateAutoHideSuspension()
            }
            .onChange(of: model.isMultiSelecting) {
                if model.isMultiSelecting { setToolbarExpanded(true) }
            }
    }

    /// 数据源变化触发的重建与自动收起判定。
    private var panelDataChanges: some View {
        panelSelectionChanges
            .onChange(of: appState.records) {
                model.rebuildDisplayedRecords()
                model.ensureValidSelection()
            }
            .onChange(of: appState.todos) { model.sourceDataChanged() }
            .onChange(of: appState.qrCodes) { model.sourceDataChanged() }
            .onChange(of: appState.historyRevision) { model.reloadFolderMembers() }
            .onChange(of: model.openFolderID) { updateAutoHideSuspension() }
            .onChange(of: dragState.isDragging) { updateAutoHideSuspension() }
            .onChange(of: isPanelVisible) {
                // 面板收起时网格气泡跟着关掉，不留在屏幕上；同时在离屏后补齐粘贴冻结的顺序。
                if !isPanelVisible {
                    model.closeFolder()
                    model.unfreezeAfterDismissIfNeeded()
                }
            }
            .onChange(of: appState.groups) {
                model.rebuildDisplayedRecords()
                model.ensureValidSelection()
            }
            .onDisappear {
                model.cancelPendingSearch()
                collapseTask?.cancel()
                collapseTask = nil
                introTask?.cancel()
                introTask = nil
                // 视图消失说明面板被隐藏或形态被切换，进行中的拖放会话必须结束，
                // 否则拖影会残留在屏幕上。
                cancelActiveLift()
                onAutoHideSuspensionChange(false)
            }
    }

    /// 几何布局与背景铺底。
    private var panelLayout: some View {
        GeometryReader { geometry in
            panelSurfaces
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                .environment(\.panelBackdropViewportSize, geometry.size)
                // 横幅要放在命中区域的收集范围之内，否则登记不上，按钮点击会穿透到下层应用。
                .overlay(alignment: .bottom) {
                    feedbackOverlay
                }
                .coordinateSpace(name: ClotheslineCoordinateSpace.root)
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
                .onPreferenceChange(ClotheslineHitRegionKey.self) { regions in
                    // 登记 SwiftUI 坐标，换算到 AppKit 坐标由宿主视图在命中测试时现场做，
                    // 这样面板高度变化后命中区依然准确。
                    hitRegionStore.update(regions)
                }
        }
    }

    /// 面板图层：晾衣架、工具控件、检查器与删除确认浮层。
    private var panelSurfaces: some View {
        ZStack(alignment: .top) {
            rail

            // 悬浮工具控件：默认收成小胶囊，悬停或点击时展开。
            toolbar

            if model.inspectorMode != nil {
                inspectorLayer
            }

            if model.deleteConfirmation != nil {
                deleteConfirmationLayer
            }
        }
    }

    /// 转换浮层、删除确认、收藏夹网格或拖放进行期间不自动收起面板：
    /// 网格气泡是单独的窗口，它拿到焦点时面板会失去焦点；
    /// 拖放途中气泡若先自动关闭，也不能提前恢复自动隐藏。
    private func updateAutoHideSuspension() {
        onAutoHideSuspensionChange(
            model.inspectorMode != nil
                || model.deleteConfirmation != nil
                || model.openFolderID != nil
                || dragState.isDragging
        )
    }

    /// 终止进行中的拖放，把界面恢复到未拖拽状态。
    private func cancelActiveLift() {
        guard dragState.isDragging else { return }
        dragState.end()
        onDragWindowStateChange?(false)
        updateAutoHideSuspension()
    }

    // MARK: - Intro

    /// 当前这次展示是否还在播放入场动画。
    ///
    /// 由「已结束的展示序号」推出而不是单独存一个开关：
    /// 展示序号一变，同一次更新里新建的卡片就能读到 true，不存在先后顺序问题。
    private var isIntroPlaying: Bool {
        !reduceMotion && introEndedPresentation != appState.historyPresentationID
    }

    /// 入场动画只持续一小段时间，期间新建的卡片从偏转位置晃回静止角度。
    private func scheduleIntroEnd() {
        introTask?.cancel()
        let presentation = appState.historyPresentationID
        introTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            introEndedPresentation = presentation
        }
    }

    /// 用户点了卡片就立即结束入场：整排卡片停止摆动，
    /// 不再和选中、粘贴后的收起动画争抢渲染。
    private func endIntroNow() {
        introTask?.cancel()
        introTask = nil
        introEndedPresentation = appState.historyPresentationID
    }

    // MARK: - Rail

    /// 横杆与卡片。位于工具条预算区之下，只有这一块（加上工具条）会接收鼠标，
    /// 其余透明区域让点击穿透到下层应用。
    ///
    /// 整条滚动区只登记一块命中区域：命中区域登记在滚动坐标系之外，
    /// 若每张卡片各登记一块，滚动时每帧所有卡片的位置都在变，
    /// 偏好值会逐帧刷新并反复触发窗口鼠标状态重算。
    private var rail: some View {
        let empty = model.selectedFilter.emptyState(isSearching: !model.searchText.isEmpty)
        return ClotheslineRailView(
            items: model.displayedItems,
            selectedItemID: model.selectedItemID,
            groupColors: model.displayedGroupColors,
            checkedRecordIDs: model.isMultiSelecting ? Set(model.multiSelection) : nil,
            openFolderID: model.openFolderID,
            folderAnchorID: model.folderAnchorID,
            liftedItemID: dragState.liftedItemID,
            liftedRotation: dragState.liftedRotation,
            playsIntro: isIntroPlaying,
            resultsRevision: model.resultsRevision,
            emptySymbol: empty.symbol,
            emptyTitle: empty.title,
            emptyDetail: empty.detail,
            actions: slotActions
        )
        .equatable()
        .frame(height: ClotheslineLayout.railHeight)
        .clotheslineHitRegion(.content)
        .padding(.top, CGFloat(ClotheslineLayout.toolbarZoneHeight))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var slotActions: ClotheslineSlotActions {
        ClotheslineSlotActions(
            select: { item, modifiers in
                endIntroNow()
                model.handleClick(item, modifiers: modifiers)
            },
            activate: { item in
                model.activate(item)
            },
            folderPopover: {
                guard let summary = model.openFolderSummary else { return AnyView(EmptyView()) }
                return AnyView(FolderGridPopover(
                    grid: model.folderGrid,
                    appState: appState,
                    summary: summary,
                    drag: FolderTileDragHandlers(
                        began: { item, sessionID in beginLift(item, sessionID: sessionID) },
                        ended: { item, sessionID, point, operation, reason in
                            endLift(
                                item,
                                sessionID: sessionID,
                                at: point,
                                operation: operation,
                                reason: reason,
                                closesFolder: true
                            )
                        },
                        failed: {
                            appState.showClipboardFeedback(L("无法拖放：原始数据不可用，或文件已被移动或删除。请重新复制后再试。", "Cannot drag: original data is unavailable, or the file was moved or deleted. Copy again and retry."))
                        }
                    )
                ))
            },
            closeFolder: { model.closeFolder() },
            folderArrowEdge: appState.settings.historyPanelPlacement.edge == .top ? .bottom : .top,
            dragBegan: { item, sessionID in
                beginLift(item, sessionID: sessionID)
            },
            dragEnded: { item, sessionID, point, operation, reason in
                endLift(item, sessionID: sessionID, at: point, operation: operation, reason: reason)
            },
            dragFailed: {
                appState.showClipboardFeedback(L("无法拖放：原始数据不可用，或文件已被移动或删除。请重新复制后再试。", "Cannot drag: original data is unavailable, or the file was moved or deleted. Copy again and retry."))
            },
            contextMenuItems: { item in
                contextMenuItems(for: item)
            },
            loadMore: {
                requestMoreHistory()
            }
        )
    }

    private func requestMoreHistory() {
        guard appState.historyHasMore, !isLoadingMore else { return }
        isLoadingMore = true
        Task { @MainActor in
            await appState.loadMoreHistoryPage()
            isLoadingMore = false
        }
    }

    // MARK: - Toolbar

    /// 工具条居中悬浮在横杆上方：收起时只留搜索框和条数，悬停时在两侧铺开完整操作。
    ///
    /// 搜索框在两种状态下是同一个视图，展开收起不会打断输入或丢掉焦点。
    /// 横杆在它下面，卡片不会与它重叠，因此不必再靠边停放。
    private var toolbar: some View {
        toolbarCapsule
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isToolbarExpanded)
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: model.isMultiSelecting)
    }

    private var toolbarCapsule: some View {
        HStack(spacing: 12) {
            if model.isMultiSelecting {
                multiSelectBar
                    .transition(.opacity)
            } else {
                standardToolbarContent
            }
        }
        .padding(.horizontal, isToolbarExpanded || model.isMultiSelecting ? 14 : 6)
        .padding(.vertical, 6)
        .background(toolbarBackground)
        .contentShape(Rectangle())
        .onHover(perform: handleToolbarHover)
        .clotheslineHitRegion(.control)
    }

    /// 多选模式的操作条。
    private var multiSelectBar: some View {
        HStack(spacing: 10) {
            Label(L("已选 \(model.multiSelection.count) 条", "\(model.multiSelection.count) selected"), appSymbol: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PanelDesign.textPrimary)
                .lineLimit(1)
                .padding(.leading, 4)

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

            Button {
                model.exitMultiSelect()
            } label: {
                Text(L("完成", "Done"))
            }
            .buttonStyle(CapsuleActionButtonStyle(isProminent: true))
            .help(L("退出多选（Esc）", "Exit multi-select (Esc)"))
        }
    }

    @ViewBuilder
    private var standardToolbarContent: some View {
        if isToolbarExpanded {
            PanelToolbarIconButton(systemName: "arrow.clockwise", helpText: L("回到最新记录", "Back to Latest")) {
                model.returnToLatest()
            }
            .transition(.opacity)
        }

        PanelSearchField(
            placeholder: L("搜索内容或来源应用", "Search content or source app"),
            text: $model.searchText,
            width: 220,
            focusRequestID: model.searchFocusRequestID,
            onSubmit: model.pasteSelectedRecord,
            onFocusChange: { model.isSearchFocused = $0 }
        )

        if isToolbarExpanded {
            expandedActions
                .transition(.opacity)
        } else {
            HStack(spacing: 5) {
                if model.selectedFilter != model.defaultFilter {
                    activeFilterChip(model.selectedFilter)
                }
                if PanelDesign.isSakuraClothesline {
                    SakuraBlossomMark(
                        size: 11,
                        petalFill: PanelDesign.SakuraClothesline.toolbarBlossomPetal,
                        centerFill: PanelDesign.accent,
                        coreFill: Color.white
                    )
                }
                Text(model.itemCountText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PanelDesign.textSecondary)
            }
            .padding(.trailing, 2)
            .transition(.opacity)
        }

        // 收集模式提示放在工具条里：工具条下面就是横杆和夹子，没有空位。
        if let collecting = appState.collectingGroupID.flatMap(appState.group(id:)) {
            GroupCollectingChip(group: collecting) {
                appState.stopCollecting()
                model.showFeedback(.groupCollectingStopped(collecting.name))
            }
            .transition(.opacity)
        }
    }

    /// 工具条收起时，若当前停留在非「全部」分类，显示轻量标签提醒正在复用上次筛选。
    private func activeFilterChip(_ filter: HistoryFilter) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(filter.tint)
                .frame(width: 6, height: 6)
            Text(filter.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(filter.tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(filter.tint.opacity(PanelDesign.isDark ? 0.2 : 0.12), in: Capsule())
    }

    /// 悬停时出现在搜索框右侧的筛选与操作。
    private var expandedActions: some View {
        HStack(spacing: 12) {
            HStack(spacing: PanelDesign.spacingXS) {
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
                helpText: model.selectedRecord?.isFavorite == true ? L("取消收藏", "Unfavorite") : L("收藏", "Favorite"),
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

            groupMenuButton

            PanelToolbarIconButton(systemName: "checkmark.circle", helpText: L("多选（⌘ 或 ⇧ 点击卡片也可以）", "Multi-select (or ⌘/⇧-click cards)")) {
                model.enterMultiSelect()
            }
            .disabled(!model.canMultiSelect || model.displayedItems.allSatisfy { $0.record == nil })

            if model.selectedFilter.showsHistoryRecords {
                PanelToolbarIconButton(systemName: "trash", helpText: L("删除当前分类的记录", "Delete Items in Current Filter"), action: model.requestDeleteConfirmation)
            }

            PanelToolbarIconButton(systemName: "gearshape", helpText: L("打开设置", "Open Settings"), action: onOpenSettings)

            PanelToolbarIconButton(systemName: "xmark", helpText: L("关闭复制面板", "Close History Panel"), action: onClose)
        }
    }

    /// 「收藏夹」按钮：作用于当前选中的记录，弹出收藏到收藏夹菜单。
    private var groupMenuButton: some View {
        // 和其他工具条图标用同一个按钮，点击时在光标处弹出菜单。
        PanelToolbarIconButton(systemName: "folder", helpText: L("收藏到收藏夹（⌘G 新建收藏夹）", "Add to Collection (⌘G New Collection)")) {
            if let record = model.selectedRecord {
                HistoryMenuPopup.show(model.addToGroupEntries(for: [record.id]))
            }
        }
        .disabled(model.selectedRecord == nil)
    }

    /// 工具条的实色底。透明背景下必须保证控件可读；启用自定义背景图时作为视口取景窗显示对应切片。
    @ViewBuilder
    private var toolbarBackground: some View {
        let shape = RoundedRectangle(cornerRadius: PanelDesign.radius + 6, style: .continuous)
        if backdropStore.isActive && !reduceTransparency {
            ZStack {
                shape
                    .fill(PanelDesign.bgElevated)
                    .shadow(
                        color: PanelDesign.isSakuraClothesline
                            ? PanelDesign.SakuraClothesline.toolbarShadow
                            : Color.black.opacity(0.22),
                        radius: PanelDesign.isSakuraClothesline ? 12 : 10,
                        x: 0,
                        y: 4
                    )
                ViewportBackdropSurface(
                    shape: shape,
                    coordinateSpaceName: ClotheslineCoordinateSpace.root,
                    scrimColor: PanelDesign.bgElevated,
                    isDark: PanelDesign.isDark
                )
            }
            .overlay(
                shape.stroke(
                    PanelDesign.isSakuraClothesline
                        ? PanelDesign.SakuraClothesline.toolbarBorder
                        : PanelDesign.hairline,
                    lineWidth: 1
                )
            )
        } else if PanelDesign.isSakuraClothesline {
            shape
                .fill(
                    LinearGradient(
                        colors: PanelDesign.SakuraClothesline.toolbarGradientColors,
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    shape.stroke(PanelDesign.SakuraClothesline.toolbarBorder, lineWidth: 1)
                )
                .shadow(
                    color: PanelDesign.SakuraClothesline.toolbarShadow,
                    radius: 12,
                    x: 0,
                    y: 4
                )
        } else {
            shape
                .fill(PanelDesign.bgElevated)
                .overlay(
                    shape.stroke(PanelDesign.hairline, lineWidth: 1)
                )
                .shadow(
                    color: Color.black.opacity(0.22),
                    radius: 10,
                    x: 0,
                    y: 4
                )
        }
    }

    /// 搜索框收起后仍在，输入不受影响；只有转换面板打开时保持展开。
    private var canAutoCollapseToolbar: Bool {
        model.inspectorMode == nil && model.deleteConfirmation == nil && !model.isMultiSelecting
    }

    private func setToolbarExpanded(_ expanded: Bool, animated: Bool = true) {
        collapseTask?.cancel()
        collapseTask = nil
        guard isToolbarExpanded != expanded else { return }
        if animated, !reduceMotion {
            withAnimation(PanelDesign.quickAnimation) { isToolbarExpanded = expanded }
        } else {
            isToolbarExpanded = expanded
        }
    }

    /// 悬停即展开；移开后稍等片刻自动收起。
    private func handleToolbarHover(_ hovering: Bool) {
        collapseTask?.cancel()
        collapseTask = nil
        if hovering {
            setToolbarExpanded(true)
            return
        }
        guard isToolbarExpanded, canAutoCollapseToolbar else { return }
        collapseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, canAutoCollapseToolbar else { return }
            setToolbarExpanded(false)
        }
    }

    // MARK: - Inspector

    /// 转换面板以悬浮层形式盖在横杆上方，而不是占据右侧抽屉。
    @ViewBuilder
    private var inspectorContent: some View {
        if model.inspectorMode?.isGroupEditor == true {
            GroupEditorPanel(model: model)
                .frame(width: 420)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HistoryInspectorPanel(model: model)
                .frame(width: 480, height: 260)
        }
    }

    private var inspectorLayer: some View {
        inspectorContent
            .clipShape(RoundedRectangle(cornerRadius: PanelDesign.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PanelDesign.radius, style: .continuous)
                    .stroke(PanelDesign.hairline, lineWidth: 1)
            )
            .shadow(color: PanelDesign.trayShadow, radius: 18, x: 0, y: 8)
            .padding(.top, 6)
            .transition(.opacity.combined(with: .move(edge: .top)))
            .zIndex(2)
            .clotheslineHitRegion(.panel)
    }

    /// 删除确认框悬浮在横杆上方。背景保持透明，只有确认框本身接收鼠标。
    private var deleteConfirmationLayer: some View {
        HistoryDeleteConfirmationDialog(
            state: Binding(
                get: { model.deleteConfirmation ?? HistoryDeleteConfirmation(scope: .all, scopeTitle: "") },
                set: { model.deleteConfirmation = $0 }
            ),
            countMatching: appState.historyDeletionCount,
            onCancel: model.cancelDeleteConfirmation,
            onConfirm: model.performDelete
        )
        .padding(.top, 6)
        .transition(.opacity.combined(with: .move(edge: .top)))
        .zIndex(3)
        .clotheslineHitRegion(.panel)
    }

    // MARK: - Feedback

    @ViewBuilder
    private var feedbackOverlay: some View {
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

    private func feedbackBanner(_ feedback: HistoryFeedback) -> some View {
        PanelFeedbackBanner(
            message: feedback.message,
            systemImage: feedback.systemImage,
            tint: feedback.tint,
            actionTitle: feedbackActionTitle(feedback),
            action: feedbackAction(feedback),
            dismiss: { model.feedback = nil }
        )
        .clotheslineHitRegion(.control)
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
        .clotheslineHitRegion(.control)
    }

    // MARK: - Context menu

    /// 卡片的右键菜单项。
    ///
    /// 拖拽源视图铺在卡片上会盖住 SwiftUI 的 `.contextMenu`，
    /// 因此菜单在这里用 AppKit 构造，两处共用同一份定义。
    private func contextMenuItems(for item: HistoryPanelItem) -> [NSMenuItem] {
        // 多选模式下右键不弹菜单，免得和批量操作混在一起。
        guard !model.isMultiSelecting else { return [] }
        // 每次弹出菜单都新建一个目标并绑定这张卡片的动作，
        // 避免多张卡片的菜单共用一个单例导致动作串味。
        let target = HistoryMenuActionTarget()
        return target.menuItems(model.menuEntries(for: item))
    }

    // MARK: - Drag & drop

    /// 拖拽开始：挂起面板自动隐藏，面板淡出并让出鼠标命中，被拎起的卡片轻微旋转。
    private func beginLift(_ item: HistoryPanelItem, sessionID: UUID) {
        dragState.begin(sessionID: sessionID, itemID: item.id, origin: NSEvent.mouseLocation)
        // 拖拽期间不能因为失焦或外部点击而自动隐藏。
        updateAutoHideSuspension()
        // 面板浮在目标 App 之上会让出鼠标命中，否则下层 App 收不到 drop。
        onDragWindowStateChange?(true)
        // 结束回调不一定送达，面板隐藏时由外部强制复原。
        onRegisterDragRecovery? { [dragState] in
            dragState.end()
        }
    }

    /// 拖拽结束：按系统给出的结果决定是原生插入、合成 ⌘V 降级，还是取消。
    private func endLift(
        _ item: HistoryPanelItem,
        sessionID: UUID,
        at point: NSPoint,
        operation: NSDragOperation,
        reason: ClotheslineDropPolicy.EndReason,
        closesFolder: Bool = false
    ) {
        // 面板隐藏、形态切换或新拖拽已提前复位状态时，忽略旧会话迟到的结束回调。
        guard dragState.isActive(sessionID: sessionID) else { return }
        let origin = dragState.dragOrigin
        defer {
            dragState.end()
            if closesFolder {
                model.closeFolder()
            }
            onDragWindowStateChange?(false)
            updateAutoHideSuspension()
        }
        guard let record = item.pasteRecord else {
            return
        }

        // 目标已原生接收载荷，不需要再粘贴；否则按结束原因与位移决定后续。
        let distance = hypot(point.x - origin.x, point.y - origin.y)
        let outcome = ClotheslineDropPolicy.outcome(
            operationAccepted: !operation.isEmpty,
            dropDistance: distance,
            reason: reason
        )
        switch outcome {
        case .acceptedNatively:
            model.showFeedback(.dragAcceptedNatively)
            return
        case .cancelled:
            model.showFeedback(.dragCancelled)
            return
        case .needsSynthesizedPaste:
            break
        }

        // 目标不接收 drop，用落点做 AX 命中测试找到目标 App，
        // 复用既有的粘贴管线完成降级粘贴。
        let target = ClotheslineDropResolver.application(atScreenPoint: point)
            ?? fallbackPasteTarget
        guard let target else {
            // 连兜底目标都没有，只把内容留在剪贴板里。
            if ClipboardCoordinator.shared.writeRecord(record, policy: .ignore) {
                model.showFeedback(.dragCopiedToClipboardOnly)
            } else {
                model.showFeedback(.persistenceFailed)
            }
            return
        }

        PasteController.paste(record: record, targetApplication: target, source: "clothesline-drop") { result in
            switch result {
            case .pasted:
                SoundFeedbackManager.shared.play(.clipboardPaste)
                model.showFeedback(.dragPastedToTarget)
                onClose()
            case .copiedNoTarget, .activationFailed:
                model.showFeedback(.dragCopiedToClipboardOnly)
            case .writeFailed:
                model.showFeedback(.persistenceFailed)
            case .copiedNeedsPermission:
                model.showFeedback(.dragNeedsPermission)
            }
        }
    }

    /// 降级粘贴的兜底目标：面板打开前的前台应用。
    private var fallbackPasteTarget: NSRunningApplication? {
        onResolveFallbackPasteTarget?()
    }

    // MARK: - Actions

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
            // 拖拽进行中时，Esc 属于拖放会话：系统会取消这次拖放。
            // 面板既不能关闭，也不能把内容粘到目标应用，
            // 因此这里不消费事件，让它继续传到拖放会话。
            if dragState.isDragging {
                return false
            }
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
            guard model.isSearchFocused else { return false }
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
