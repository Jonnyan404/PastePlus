import AppKit
import Combine
import PastePlusCore

/// 晾衣架的拖拽状态。
///
/// 拖放会话的结束回调不一定送达（源视图被释放、面板被隐藏、形态被切换），
/// 因此这份状态必须能被面板控制器在外部强制复位，
/// 否则窗口会永久失去鼠标响应、界面停留在拖拽中。
@MainActor
final class ClotheslineDragState: ObservableObject {
    /// 是否有拖拽正在进行。
    @Published private(set) var isDragging = false
    /// 正在被拎起的卡片。
    @Published private(set) var liftedItemID: HistoryPanelItemID?
    /// 被拎起的相纸的旋转角度。
    @Published private(set) var liftedRotation: Double = 0
    /// 拖拽起点（屏幕坐标），用于识别「原地松手」这种取消操作。
    @Published private(set) var dragOrigin: NSPoint = .zero

    func begin(itemID: HistoryPanelItemID, origin: NSPoint) {
        liftedItemID = itemID
        liftedRotation = -4
        dragOrigin = origin
        isDragging = true
    }

    /// 结束拖拽并复原全部状态。
    func end() {
        liftedItemID = nil
        liftedRotation = 0
        isDragging = false
    }
}
