import SwiftUI

/// 独立于窗口控制器，避免视图反向持有控制器形成循环引用。
@MainActor
final class PanelVisibilityState: ObservableObject {
    @Published var isVisible = false
}

/// 保留根视图身份，只向子视图传递窗口的实际显隐状态。
struct PanelVisibilityHost<Content: View>: View {
    @ObservedObject var visibility: PanelVisibilityState
    let content: Content

    var body: some View {
        content.environment(\.isPanelVisible, visibility.isVisible)
    }
}

private struct PanelVisibilityKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 非浮动面板中的预览默认允许加载。
    var isPanelVisible: Bool {
        get { self[PanelVisibilityKey.self] }
        set { self[PanelVisibilityKey.self] = newValue }
    }
}
