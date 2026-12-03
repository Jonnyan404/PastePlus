#if PASTEPLUS_DEBUG_TOOLS
import Foundation

/// 调试版给自动化脚本用的稳定界面标识，不随界面语言变化。正式版不加这些标识。
public enum AccessibilityIdentifiers {
    public static let historyPanel = "pasteplus.history.panel"
    public static let dropdownPanel = "pasteplus.dropdown.panel"
    public static let todoPanel = "pasteplus.todo.panel"
    public static let settingsPanel = "pasteplus.settings.panel"
    public static let collagePanel = "pasteplus.collage.panel"
}
#endif
