import AppKit
import Combine
import PastePlusCore
import SwiftUI

/// 历史面板两种形态共用的状态与行为。
///
/// 标准卡片栏与晾衣架只是布局不同，搜索、筛选、分页、收藏、待办与二维码转换
/// 的语义完全一致，因此这些逻辑集中在这里，视图只负责排版。
@MainActor
final class HistoryPanelViewModel: ObservableObject {
    let appState: AppState

    var onPaste: (ClipboardRecord) -> Void
    /// 粘贴不在历史里的内容（待办、二维码），不会把它当作一次使用写回历史。
    var onPasteDerived: (ClipboardRecord) -> Void
    var onViewTodos: () -> Void
    var onClose: () -> Void
    var onAutoHideSuspensionChange: (Bool) -> Void

    @Published var selectedItemID: HistoryPanelItemID?
    @Published var selectedFilter: HistoryFilter = .all
    /// Live field text (updates every keystroke).
    @Published var searchText = ""
    /// Applied to filtering after debounce — avoids FuzzySearch on 1000+ rows per key.
    @Published var debouncedSearchText = ""
    /// Cached list for UI + keyboard nav. Never recompute on mere selection changes.
    @Published var displayedItems: [HistoryPanelItem] = []
    /// 当前列表是按哪个筛选排出来的。
    private(set) var displayedFilter: HistoryFilter = .all
    /// 结果集换代序号：搜索词或筛选变化后换出一批新结果时递增，列表据此回到起点。
    @Published private(set) var resultsRevision = 0
    @Published var searchFocusRequestID = 0
    @Published var isSearchFocused = false
    @Published var inspectorMode: HistoryInspectorMode?
    @Published var categoryPath = TodoFactory.displayCategoryPath(TodoFactory.defaultCategoryPath)
    @Published var priority: TodoPriority = .normal
    @Published var dueDate: Date?
    @Published var todoTitle = ""
    @Published var qrContent = ""
    @Published var qrErrorMessage: String?
    @Published var feedback: HistoryFeedback?
    /// 右上角删除按钮的二次确认；打开期间面板按键交给确认框。
    @Published var deleteConfirmation: HistoryDeleteConfirmation?

    // MARK: Groups state

    /// 收藏夹网格气泡的状态，三种历史形态共用同一套实现。
    let folderGrid: FolderGridState
    private var folderGridObservation: AnyCancellable?
    /// 不在卡片流里的选中项（收藏夹网格里的记录）。
    var detachedSelection: HistoryPanelItem?
    /// 当前列表里每条记录的收藏夹颜色，成员卡片的色带用。
    @Published var displayedGroupColors: [UUID: [Int]] = [:]
    /// 新建 / 编辑收藏夹浮层的草稿。
    @Published var groupDraftName = ""
    @Published var groupDraftColorIndex = 0
    @Published var groupDraftCollects = false
    var groupDraftRecordIDs: [UUID] = []

    // MARK: Multi-selection state

    /// 是否处于多选模式。
    @Published var isMultiSelecting = false
    /// 勾选的记录，按勾选先后排列。同一条记录不管在哪张卡片上勾都算同一条。
    @Published var multiSelection: [UUID] = []
    /// 勾选记录的内容，批量收藏时要知道它们原来的收藏状态。
    var multiSelectedRecords: [UUID: ClipboardRecord] = [:]
    /// ⇧ 点击连选的起点。
    var selectionAnchor: HistoryPanelItemID?
    /// 多选操作条上的删除需要再点一次确认。
    @Published var isConfirmingMultiDelete = false

    var openFolderID: UUID? { folderGrid.openFolderID }
    /// 网格气泡挂在哪张卡片上：收藏夹卡片本身，或从记录右键「打开收藏夹」时的那张记录卡片。
    var folderAnchorID: HistoryPanelItemID? { folderGrid.anchor?.base as? HistoryPanelItemID }

    /// Delay before running fuzzy filter while typing.
    private static let searchDebounceNanoseconds: UInt64 = 220_000_000

    private var searchDebounceTask: Task<Void, Never>?
    /// 粘贴后面板正在收起。粘贴会把这条记录挪到历史首位，
    /// 收起途中列表若跟着重排，就会看到被粘贴的卡片滑走；因此冻结到下一次展示。
    private var isDismissingAfterPaste = false

    init(
        appState: AppState,
        onPaste: @escaping (ClipboardRecord) -> Void = { _ in },
        onPasteDerived: ((ClipboardRecord) -> Void)? = nil,
        onViewTodos: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {},
        onAutoHideSuspensionChange: @escaping (Bool) -> Void = { _ in }
    ) {
        self.appState = appState
        let initialTab = appState.consumePendingHistoryTab() ?? appState.lastHistoryTab
        let initialFilter = appState.settings.historyTabs.resolvedTab(for: initialTab)
        self.selectedFilter = initialFilter
        self.displayedFilter = initialFilter
        self.onPaste = onPaste
        self.onPasteDerived = onPasteDerived ?? onPaste
        self.onViewTodos = onViewTodos
        self.onClose = onClose
        self.onAutoHideSuspensionChange = onAutoHideSuspensionChange
        folderGrid = FolderGridState(appState: appState)
        // 网格状态变化时面板也要重绘（卡片上的「已打开」、气泡挂在哪张卡片上）。
        folderGridObservation = folderGrid.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        folderGrid.onPaste = { [weak self] folderID, record in
            self?.activate(.member(groupID: folderID, record: record))
        }
        folderGrid.menuEntries = { [weak self] folderID, record in
            self?.menuEntries(for: .member(groupID: folderID, record: record)) ?? []
        }
        folderGrid.onEdit = { [weak self] folder in
            self?.selectedItemID = .group(folder.id)
            self?.beginEditGroup(folder)
        }
        folderGrid.onToggleCollecting = { [weak self] folder in self?.toggleCollecting(folder) }
        folderGrid.onToggleFavorite = { [weak self] record in self?.toggleFavorite(record) }
        folderGrid.onExport = { [weak self] folder in self?.exportGroup(folder) }
    }

    // MARK: - Tabs

    var visibleFilters: [HistoryFilter] {
        appState.settings.historyTabs.visibleTabs
    }

    var defaultFilter: HistoryFilter {
        appState.settings.historyTabs.defaultTab
    }

    var defaultReturnFilter: HistoryFilter {
        appState.settings.historyTabs.defaultReturnTab
    }

    func syncSelectedFilterWithSettings() {
        let resolved = appState.settings.historyTabs.resolvedTab(for: selectedFilter)
        guard resolved != selectedFilter else { return }
        selectedFilter = resolved
        closeFolder()
        if !canMultiSelect {
            exitMultiSelect()
        }
        rebuildDisplayedRecords()
        requestDatabasePage()
        ensureValidSelection()
    }

    func applyRequestedTab(_ tab: HistoryFilter) {
        guard visibleFilters.contains(tab) else { return }
        closeFolder()
        detachedSelection = nil
        inspectorMode = nil
        cancelDeleteConfirmation()
        if !tab.allowsRecordSelection {
            exitMultiSelect()
        }
        selectedFilter = tab
        clearSearch(immediate: true)
        rebuildDisplayedRecords()
        requestDatabasePage()
        selectFirstRecord()
    }

    // MARK: - Selection

    var selectedItem: HistoryPanelItem? {
        guard let selectedItemID else { return nil }
        if let detachedSelection, detachedSelection.id == selectedItemID { return detachedSelection }
        return displayedItems.first(where: { $0.id == selectedItemID })
    }

    /// 选中收藏夹网格里的一条记录来转待办、转二维码。它不在卡片流里，单独记下。
    func selectDetached(_ item: HistoryPanelItem) {
        detachedSelection = item
        selectedItemID = item.id
    }

    /// 选中的复制记录（含展开收藏夹里的成员）。收藏、转待办、转二维码、贴图只作用于它。
    var selectedRecord: ClipboardRecord? {
        selectedItem?.record
    }

    /// 工具条上的条数：复制记录用数据库总数，其余用当前列表的条数。
    var itemCountText: String {
        switch selectedFilter {
        case .favorites where !appState.groups.isEmpty:
            L("\(appState.groups.count) 个收藏夹 · \(appState.historyTotalCount) 条", "\(appState.groups.count) collections · \(appState.historyTotalCount) items")
        case .all, .favorites, .text, .link, .image:
            L("\(appState.historyTotalCount) 条", "\(appState.historyTotalCount) items")
        case .todos:
            L("\(appState.todos.filter { !$0.isCompleted }.count) 项未完成", "\(appState.todos.filter { !$0.isCompleted }.count) open")
        case .qrCodes:
            L("\(appState.qrCodes.count) 个", "\(appState.qrCodes.count)")
        }
    }

    /// Rebuild the cached list. Call only when query / filter / source data changes — not on selection.
    func rebuildDisplayedRecords() {
        guard !isDismissingAfterPaste else { return }
        displayedFilter = selectedFilter
        let nextItems = HistoryPanelItems.items(HistoryPanelItems.Input(
            filter: selectedFilter,
            records: appState.records,
            groups: appState.groups,
            todos: appState.todos,
            qrCodes: appState.qrCodes,
            query: debouncedSearchText
        ))
        if nextItems != displayedItems {
            displayedItems = nextItems
        }
        rebuildGroupColors()
    }

    /// 查询结果换代：重建列表并选中首项。
    ///
    /// 调用方把它包在动画里：仍在列表中的卡片从旧位置滑到新位置，
    /// 新出现和被移除的卡片淡入淡出。每次换代都走同一个动画事务，效果一致。
    func resetResults() {
        guard !isDismissingAfterPaste else { return }
        rebuildDisplayedRecords()
        resultsRevision &+= 1
        selectFirstRecord()
    }

    func selectFirstRecord() {
        let first = displayedItems.first?.id
        if selectedItemID != first {
            selectedItemID = first
        }
    }

    func ensureValidSelection() {
        if let detachedSelection, detachedSelection.id == selectedItemID { return }
        guard let selectedItemID,
              displayedItems.contains(where: { $0.id == selectedItemID }) else {
            selectFirstRecord()
            return
        }
    }

    func moveSelection(by offset: Int) {
        let items = displayedItems
        guard !items.isEmpty else { return }
        let currentIndex = selectedItemID.flatMap { id in
            items.firstIndex(where: { $0.id == id })
        } ?? 0
        let nextIndex = min(max(currentIndex + offset, 0), items.count - 1)
        let nextID = items[nextIndex].id
        guard nextID != selectedItemID else { return }
        selectedItemID = nextID
    }

    /// 待办、二维码、收藏夹这些内存里的数据变了，正在看它们时刷新列表。
    func sourceDataChanged() {
        guard selectedFilter == .todos || selectedFilter == .qrCodes else { return }
        rebuildDisplayedRecords()
        ensureValidSelection()
    }

    // MARK: - Search & query

    func scheduleSearchDebounce() {
        searchDebounceTask?.cancel()
        // Clearing search should refresh the full list immediately.
        if searchText.isEmpty {
            if debouncedSearchText != "" {
                debouncedSearchText = ""
            } else {
                // Already empty query — still ensure list matches filter-only state.
                requestDatabasePage()
            }
            return
        }
        let query = searchText
        searchDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.searchDebounceNanoseconds)
            guard !Task.isCancelled else { return }
            // Only apply if the field still matches (avoid stale late updates).
            if searchText == query {
                debouncedSearchText = query
            }
        }
    }

    func clearSearch(immediate: Bool) {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        searchText = ""
        if immediate {
            if debouncedSearchText != "" {
                debouncedSearchText = ""
            } else {
                requestDatabasePage()
            }
        }
    }

    private func currentHistoryQuery() -> HistoryQuery {
        HistoryQuery(
            query: debouncedSearchText,
            kind: selectedFilter.queryKind,
            favoritesOnly: selectedFilter.favoritesOnly,
            // 不搜索时，放进收藏夹的收藏只出现在收藏夹卡片里。
            excludingFolderMembers: selectedFilter == .favorites && debouncedSearchText.isEmpty,
            offset: 0,
            limit: 200
        )
    }

    func requestDatabasePage() {
        // 待办、二维码、收藏夹都在内存里，直接换出新结果。
        guard selectedFilter.showsHistoryRecords else {
            resetResults()
            return
        }
        let query = currentHistoryQuery()
        // 从待办、二维码切回来时，数据库结果可能就是这一页，不会再触发换代，这里主动换出。
        // 只在列表确实显示着待办或二维码时才做：重新打开面板时多换一次会带出一次滚动动画。
        if appState.loadedHistoryQuery == query, !displayedFilter.showsHistoryRecords {
            resetResults()
        }
        appState.requestHistoryPage(query: query)
    }

    // MARK: - Inspector

    var selectedQRCodeDefaultContent: String? {
        selectedRecord.flatMap(QRCodeFactory.defaultContent(from:))
    }

    var canCreateTodo: Bool {
        selectedRecord != nil && !todoTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canGenerateQRCode: Bool {
        selectedQRCodeDefaultContent != nil && !QRCodeFactory.normalizedContent(qrContent).isEmpty
    }

    var hasDueDate: Binding<Bool> {
        Binding {
            self.dueDate != nil
        } set: { enabled in
            self.dueDate = enabled ? (self.dueDate ?? Calendar.current.startOfDay(for: Date())) : nil
        }
    }

    var dueDateBinding: Binding<Date> {
        Binding {
            self.dueDate ?? Date()
        }
        set: { self.dueDate = $0 }
    }

    func openInspector(_ mode: HistoryInspectorMode) {
        guard selectedRecord != nil else { return }
        inspectorMode = mode
        resetInspectorForms()
    }

    func resetInspectorForms() {
        todoTitle = selectedRecord?.preview ?? ""
        if categoryPath == TodoFactory.defaultCategoryPath || categoryPath == "Recent Todos" {
            categoryPath = TodoFactory.displayCategoryPath(TodoFactory.defaultCategoryPath)
        }
        qrContent = selectedQRCodeDefaultContent ?? ""
        qrErrorMessage = nil
        dueDate = nil
        priority = .normal
    }

    func createTodoFromSelection() {
        guard let record = selectedRecord else { return }
        guard appState.createTodo(
            from: record,
            title: todoTitle,
            categoryPath: categoryPath,
            externalLink: record.urlString.flatMap(URL.init(string:)),
            dueDate: dueDate,
            priority: priority
        ) else {
            showFeedback(.persistenceFailed)
            return
        }
        showFeedback(.todoCreated)
    }

    func generateQRCodeFromSelection() {
        guard let record = selectedRecord else { return }
        do {
            let qrCode = try appState.createQRCode(from: record, content: qrContent)
            qrErrorMessage = nil
            if copyQRCodeImageToPasteboard(qrCode) {
                showFeedback(.qrCodeCreatedAndCopied)
            } else {
                showFeedback(.qrCodeCreated)
            }
        } catch QRCodeError.emptyContent {
            qrErrorMessage = L("请选择文本或链接记录，并填写二维码内容。", "Select a text or link item and enter QR code content.")
        } catch {
            qrErrorMessage = L("二维码生成失败，请重试。", "Failed to generate QR code. Please try again.")
        }
    }

    @discardableResult
    private func copyQRCodeImageToPasteboard(_ qrCode: QRCodeRecord) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: qrCode.imagePath)) else {
            return false
        }
        return ClipboardCoordinator.shared.writePNG(data, policy: .ignore)
    }

    // MARK: - Record mutations

    /// 收藏状态以持久化结果为准，失败沿用面板内反馈；取消收藏会立即移出所有收藏夹。
    func toggleFavorite(_ record: ClipboardRecord) {
        Task { @MainActor in
            if !(await appState.toggleFavorite(record)) {
                showFeedback(.persistenceFailed)
            }
        }
    }

    func deleteRecord(_ record: ClipboardRecord) {
        guard appState.deleteRecord(record) else {
            showFeedback(.persistenceFailed)
            return
        }
        selectFirstRecord()
        showFeedback(.recordDeleted)
    }

    /// 删除当前筛选下的全部记录，确认框里可以扩大到全部历史。
    func requestDeleteConfirmation() {
        deleteConfirmation = HistoryDeleteConfirmation(
            scope: selectedFilter.deleteScope,
            scopeTitle: selectedFilter.title
        )
    }

    func cancelDeleteConfirmation() {
        deleteConfirmation = nil
    }

    func performDelete(_ deletion: HistoryDeletion) {
        cancelDeleteConfirmation()
        Task { @MainActor in
            guard let removed = await appState.deleteHistory(deletion) else {
                showFeedback(.persistenceFailed)
                return
            }
            selectFirstRecord()
            showFeedback(.historyDeleted(count: removed))
        }
    }

    /// 确认框打开时返回 true，表示按键已由确认框处理。
    func handleDeleteConfirmationKey(_ event: NSEvent) -> Bool? {
        guard var state = deleteConfirmation else { return nil }
        guard let result = state.handleKey(event) else { return false }
        switch result {
        case .handled:
            deleteConfirmation = state
        case .cancel:
            cancelDeleteConfirmation()
        case .confirm(let deletion):
            performDelete(deletion)
        }
        return true
    }

    func pasteSelectedRecord() {
        guard let selectedItem else { return }
        activate(selectedItem)
    }

    /// 双击或回车：收藏夹展开收起，其余粘贴。
    func activate(_ item: HistoryPanelItem) {
        // 多选模式下单击负责勾选，双击和回车不粘贴。
        guard !isMultiSelecting else { return }
        if case .member = item { closeFolder() }
        switch item {
        case .group(let summary):
            openFolder(summary.id)
        case .record, .member, .todo, .qrCode:
            guard let record = item.pasteRecord else { return }
            isDismissingAfterPaste = true
            if item.isHistoryRecord {
                onPaste(record)
            } else {
                onPasteDerived(record)
            }
        }
    }

    /// 粘贴并收起面板。之后列表保持粘贴前的样子，直到下一次展示。
    func paste(_ record: ClipboardRecord) {
        isDismissingAfterPaste = true
        onPaste(record)
    }


    // MARK: - Todo & QR

    func toggleTodo(_ todo: TodoItem) {
        appState.toggleTodo(todo)
    }

    func deleteTodo(_ todo: TodoItem) {
        guard appState.deleteTodo(todo) else {
            showFeedback(.persistenceFailed)
            return
        }
        showFeedback(.todoDeleted)
    }

    func copyQRCode(_ qrCode: QRCodeRecord) {
        if copyQRCodeImageToPasteboard(qrCode) {
            showFeedback(.qrCodeCopied)
        } else {
            showFeedback(.persistenceFailed)
        }
    }

    func deleteQRCode(_ qrCode: QRCodeRecord) {
        guard appState.deleteQRCode(qrCode) else {
            showFeedback(.persistenceFailed)
            return
        }
        showFeedback(.qrCodeDeleted)
    }

    /// 删除选中的卡片：复制记录、待办或二维码。收藏夹的删除要走确认，不在这里。
    @discardableResult
    func deleteSelectedItem() -> Bool {
        switch selectedItem {
        case .record(let record), .member(_, let record):
            deleteRecord(record)
        case .todo(let todo):
            deleteTodo(todo)
        case .qrCode(let qrCode):
            deleteQRCode(qrCode)
        case .group, nil:
            return false
        }
        return true
    }

    func showFeedback(_ value: HistoryFeedback) {
        feedback = value
        let delay: TimeInterval
        if case .groupExported = value {
            delay = 6
        } else {
            delay = 4
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.feedback == value else { return }
            self.feedback = nil
        }
    }

    // MARK: - Lifecycle

    /// 面板重新显示时重置到干净状态。
    func resetForPresentation(requestedTab: HistoryFilter? = nil) {
        isDismissingAfterPaste = false
        let targetFilter = appState.settings.historyTabs.resolvedTab(
            for: requestedTab ?? appState.lastHistoryTab ?? selectedFilter
        )
        selectedFilter = targetFilter
        clearSearch(immediate: true)
        closeFolder()
        detachedSelection = nil
        exitMultiSelect()
        inspectorMode = nil
        feedback = nil
        cancelDeleteConfirmation()
        rebuildDisplayedRecords()
        requestDatabasePage()
        selectFirstRecord()
        searchFocusRequestID &+= 1
    }

    /// 面板收起动画结束后解除粘贴冻结，并在窗口不可见时补齐列表顺序，
    /// 避免下次打开滑入瞬间才重排跳动。
    func unfreezeAfterDismissIfNeeded() {
        guard isDismissingAfterPaste else { return }
        isDismissingAfterPaste = false
        rebuildDisplayedRecords()
        ensureValidSelection()
    }

    /// 晾衣架重新显示时复用上次的分类、搜索词、选中项与滚动位置，
    /// 只清理临时浮层与提示，避免切回默认标签触发异步查库与整排重建卡顿。
    func resumeForPresentation(requestedTab: HistoryFilter? = nil) {
        unfreezeAfterDismissIfNeeded()
        closeFolder()
        if detachedSelection != nil {
            detachedSelection = nil
        }
        if isMultiSelecting {
            exitMultiSelect()
        }
        if inspectorMode != nil {
            inspectorMode = nil
        }
        if feedback != nil {
            feedback = nil
        }
        if deleteConfirmation != nil {
            cancelDeleteConfirmation()
        }
        if let requestedTab, visibleFilters.contains(requestedTab) {
            selectedFilter = requestedTab
            clearSearch(immediate: true)
            rebuildDisplayedRecords()
            requestDatabasePage()
            selectFirstRecord()
        } else {
            let resolved = appState.settings.historyTabs.resolvedTab(
                for: appState.lastHistoryTab ?? selectedFilter
            )
            if selectedFilter != resolved {
                selectedFilter = resolved
                rebuildDisplayedRecords()
                requestDatabasePage()
                selectFirstRecord()
            } else {
                if selectedFilter.showsHistoryRecords {
                    let expected = currentHistoryQuery()
                    if appState.loadedHistoryQuery != expected {
                        requestDatabasePage()
                    } else if displayedFilter != selectedFilter {
                        rebuildDisplayedRecords()
                    }
                } else if displayedFilter != selectedFilter {
                    rebuildDisplayedRecords()
                }
                ensureValidSelection()
            }
        }
        searchFocusRequestID &+= 1
    }

    /// 回到默认返回分类、清空搜索并滚回最新一条记录。
    func returnToLatest() {
        let targetFilter = defaultReturnFilter
        let wasAtTarget = selectedFilter == targetFilter
            && searchText.isEmpty
            && debouncedSearchText.isEmpty
        if selectedFilter != targetFilter {
            selectedFilter = targetFilter
        }
        if !searchText.isEmpty || !debouncedSearchText.isEmpty {
            clearSearch(immediate: true)
        } else if wasAtTarget {
            // 已经在目标分类且无搜索时不会触发查库换代，主动递增让横向列表滚回起点。
            requestDatabasePage()
            resultsRevision &+= 1
        }
        selectFirstRecord()
    }

    func cancelPendingSearch() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
    }

    /// 筛选循环，供工具条与快捷键共用。
    func cycleFilter(by offset: Int = 1) {
        selectedFilter = appState.settings.historyTabs.advancedTab(from: selectedFilter, by: offset)
    }

    @discardableResult
    func selectShortcutTab(keyCode: UInt16) -> Bool {
        guard let number = HistoryFilter.fromShortcutKeyCode(keyCode) else {
            return false
        }
        if let target = appState.settings.historyTabs.tab(atShortcutNumber: number) {
            selectedFilter = target
        }
        return true
    }
}
