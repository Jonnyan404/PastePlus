#if PASTEPLUS_DEBUG_TOOLS
import Combine
import Foundation
import PastePlusCore
import SwiftUI

/// 控制通道驱动面板内部状态（分页、设置分区、多选、文件夹、拼图版式）的桥。
///
/// 命令放在 `@Published` 里，面板晚一步订阅也能收到还没执行的命令；
/// 面板执行后调用对应的 `consume…`，命令随即清空，面板之后重建时不会再执行一遍。
@MainActor
final class DebugUIControl: ObservableObject {
    struct KeyCommand: Equatable {
        let id = UUID()
        let key: String
    }

    struct HistoryCommand: Equatable {
        let id = UUID()
        let filter: HistoryFilter?
        let enterMultiSelect: Bool?
        let multiSelectCount: Int?
        let openFolderName: String?
        let closeFolder: Bool
    }

    struct CollageCommand: Equatable {
        let id = UUID()
        let aspectID: String?
        let templateID: String?
        let stylePresetID: String?
        let autoFill: Bool
    }

    @Published private(set) var settingsSection: KeyCommand?
    @Published private(set) var todoTab: KeyCommand?
    @Published private(set) var dropdownTab: KeyCommand?
    @Published private(set) var historyCommand: HistoryCommand?
    @Published private(set) var collageCommand: CollageCommand?

    func selectSettingsSection(_ key: String) {
        settingsSection = KeyCommand(key: key)
    }

    func selectTodoTab(_ key: String) {
        todoTab = KeyCommand(key: key)
    }

    func selectDropdownTab(_ key: String) {
        dropdownTab = KeyCommand(key: key)
    }

    func sendHistoryCommand(
        filter: HistoryFilter? = nil,
        enterMultiSelect: Bool? = nil,
        multiSelectCount: Int? = nil,
        openFolderName: String? = nil,
        closeFolder: Bool = false
    ) {
        historyCommand = HistoryCommand(
            filter: filter,
            enterMultiSelect: enterMultiSelect,
            multiSelectCount: multiSelectCount,
            openFolderName: openFolderName,
            closeFolder: closeFolder
        )
    }

    func sendCollageCommand(
        aspectID: String? = nil,
        templateID: String? = nil,
        stylePresetID: String? = nil,
        autoFill: Bool = false
    ) {
        collageCommand = CollageCommand(
            aspectID: aspectID,
            templateID: templateID,
            stylePresetID: stylePresetID,
            autoFill: autoFill
        )
    }

    // 订阅时 `@Published` 会立即回放当前值，此时可能正处于视图更新中；延到下一轮再清空，避免在视图更新里发布变化。

    func consumeSettingsSection(_ command: KeyCommand) {
        Task { @MainActor in if settingsSection?.id == command.id { settingsSection = nil } }
    }

    func consumeTodoTab(_ command: KeyCommand) {
        Task { @MainActor in if todoTab?.id == command.id { todoTab = nil } }
    }

    func consumeDropdownTab(_ command: KeyCommand) {
        Task { @MainActor in if dropdownTab?.id == command.id { dropdownTab = nil } }
    }

    func consumeHistoryCommand(_ command: HistoryCommand) {
        Task { @MainActor in if historyCommand?.id == command.id { historyCommand = nil } }
    }

    func consumeCollageCommand(_ command: CollageCommand) {
        Task { @MainActor in if collageCommand?.id == command.id { collageCommand = nil } }
    }
}

extension View {
    /// 给自动化脚本定位面板用。先把面板设为容器元素，标识才不会下发覆盖到每个子控件。
    func debugAutomationIdentifier(_ identifier: String) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
    }
}
#endif
