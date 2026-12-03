import AppKit
import SwiftUI

/// 沿用界面的语义键，集中映射到 Lucide，避免各处直接依赖资源名称。
enum AppSymbols {
    static let lucideNames: [String: String] = [
        "accessibility": "accessibility",
        "app": "app-window",
        "arrow.clockwise": "rotate-cw",
        "arrow.counterclockwise": "rotate-ccw",
        "arrow.left.and.right": "arrow-left-right",
        "arrow.up.and.down": "arrow-down-up",
        "arrow.up.and.down.and.arrow.left.and.right": "move",
        "arrow.up.left.and.arrow.down.right": "maximize-2",
        "arrow.up.right": "arrow-up-right",
        "arrow.uturn.backward": "undo-2",
        "arrow.uturn.forward": "redo-2",
        "button.roundedtop.horizontal": "radius",
        "calendar": "calendar",
        "calendar.badge.clock": "calendar-clock",
        "camera.viewfinder": "scan-line",
        "checklist": "list-todo",
        "checkmark": "check",
        "checkmark.circle.fill": "circle-check",
        "checkmark.seal": "badge-check",
        "circle": "circle",
        "clock.arrow.circlepath": "rotate-ccw-clock",
        "doc.on.clipboard": "clipboard-copy",
        "doc.on.doc": "copy",
        "doc.on.doc.fill": "copy",
        "ellipsis": "ellipsis",
        "exclamationmark.circle.fill": "circle-alert",
        "exclamationmark.triangle": "triangle-alert",
        "exclamationmark.triangle.fill": "triangle-alert",
        "externaldrive": "hard-drive",
        "folder": "folder",
        "gearshape": "settings",
        "globe": "globe",
        "hand.raised": "hand",
        "hand.raised.fill": "hand",
        "hourglass": "hourglass",
        "inset.filled.rectangle": "panels-top-left",
        "keyboard": "keyboard",
        "line.3.horizontal": "menu",
        "link": "link",
        "magnifyingglass": "search",
        "minus": "minus",
        "minus.magnifyingglass": "zoom-out",
        "paintbrush.pointed": "paintbrush",
        "paintpalette": "palette",
        "pencil": "pencil",
        "photo": "image",
        "photo.badge.exclamationmark": "image-off",
        "photo.badge.minus": "image-minus",
        "photo.fill": "image",
        "photo.on.rectangle.angled": "images",
        "pin": "pin",
        "pin.fill": "pin",
        "plus": "plus",
        "plus.circle.fill": "circle-plus",
        "plus.magnifyingglass": "zoom-in",
        "qrcode": "qr-code",
        "questionmark.circle": "circle-question-mark",
        "record.circle": "video",
        "record.circle.fill": "circle-dot",
        "rectangle": "square",
        "rectangle.dashed.badge.record": "screen-share",
        "rectangle.grid.2x2": "panels-top-left",
        "rectangle.roundedtop": "rectangle-horizontal",
        "shadow": "blend",
        "sparkles": "sparkles",
        "square.and.arrow.down": "download",
        "square.and.arrow.up": "upload",
        "square.dashed": "square-dashed",
        "square.roundedcorner": "square-round-corner",
        "square.grid.3x3.fill": "grid-3x3",
        "star": "star",
        "star.fill": "star",
        "star.slash": "star-off",
        "stethoscope": "stethoscope",
        "text.alignleft": "text-align-start",
        "text.viewfinder": "scan-text",
        "textformat": "type",
        "translate": "languages",
        "trash": "trash",
        "trash.fill": "trash",
        "tray": "inbox",
        "eyedropper": "pipette",
        "xmark": "x",
        "xmark.circle.fill": "circle-x",
        "xmark.octagon.fill": "octagon-x",
        // 历史面板的收藏夹、多选、待办与二维码。
        "checkmark.circle": "circle-check-big",
        "doc": "file",
        "folder.badge.plus": "folder-plus",
        "folder.fill": "folder",
        "minus.square": "square-minus",
        "photo.on.rectangle": "images",
        "square.grid.2x2": "layout-grid",
        "stop.circle": "circle-stop",
        "stop.circle.fill": "circle-stop",
        "tray.and.arrow.down": "folder-input"
    ]

    /// 缓存已解码的矢量模板图标；`NSCache` 本身线程安全，避免重复读盘。
    private nonisolated(unsafe) static let iconCache = NSCache<NSString, NSImage>()

    private static let resourceSubdirectory = "LucideIcons"

    /// 发行 `.app` 已将图标目录直接放入 `Contents/Resources/LucideIcons`；
    /// 命中时不再访问 `Bundle.module`，避免缺图时触发 SwiftPM 生成代码的 `fatalError`。
    private static let usesMainBundleIcons: Bool = {
        guard let resourceURL = Bundle.main.resourceURL else { return false }
        var isDirectory: ObjCBool = false
        let path = resourceURL.appendingPathComponent(resourceSubdirectory).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }()

    /// 发行 `.app` 直接从 `Contents/Resources/LucideIcons` 读取；裸 `swift build/run` 走 `Bundle.module`。
    private static func loadVendoredIcon(named name: String) -> NSImage? {
        let key = name as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        let bundle = usesMainBundleIcons ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: name, withExtension: "pdf", subdirectory: resourceSubdirectory),
              let image = NSImage(contentsOf: url)
        else {
            return nil
        }
        iconCache.setObject(image, forKey: key)
        return image
    }

    /// 复制后再调整尺寸和模板属性，避免污染资源缓存中的共享图像。
    static func image(for systemName: String, pointSize: CGFloat = 13) -> NSImage {
        let source = lucideNames[systemName].flatMap { loadVendoredIcon(named: $0) }
            ?? NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: pointSize, height: pointSize))
        let image = source.copy() as! NSImage
        image.size = NSSize(width: pointSize, height: pointSize)
        image.isTemplate = true
        return image
    }
}

extension Image {
    /// 资源图标需显式指定尺寸，不能依赖 SF Symbols 的字体缩放。
    init(appSymbol: String, pointSize: CGFloat = 13) {
        self = Image(nsImage: AppSymbols.image(for: appSymbol, pointSize: pointSize))
            .renderingMode(.template)
    }
}

extension Label where Title == Text, Icon == Image {
    /// 保留原生 Label 的布局、菜单适配和辅助功能语义。
    init(_ titleKey: LocalizedStringKey, appSymbol: String, pointSize: CGFloat = 13) {
        self.init { Text(titleKey) } icon: { Image(appSymbol: appSymbol, pointSize: pointSize) }
    }

    init<S: StringProtocol>(_ title: S, appSymbol: String, pointSize: CGFloat = 13) {
        self.init { Text(title) } icon: { Image(appSymbol: appSymbol, pointSize: pointSize) }
    }
}

/// 统一图形与容器尺寸，使 Lucide 图标在不同控件中保持对齐。
enum AppIconSize: Equatable {
    /// 紧凑微型：10pt 图标 / 16×16pt 容器（行内标签、微状态角标）
    case xs
    /// 小型：12pt 图标 / 20×20pt 容器（菜单项、紧凑按钮、次要操作）
    case sm
    /// 标准中型：13pt 图标 / 24×24pt 容器（侧边栏选项、标准列表项）
    case md
    /// 工具栏大型：15pt 图标 / 30×30pt 容器（面板顶部工具栏、主要操作）
    case lg
    /// 特大展示型：22pt 图标 / 44×44pt 容器（空状态卡片、功能引导大徽章）
    case xl
    /// 自定义尺寸
    case custom(pointSize: CGFloat, containerSize: CGFloat, corner: CGFloat)

    var pointSize: CGFloat {
        switch self {
        case .xs: 10
        case .sm: 12
        case .md: 13
        case .lg: 15
        case .xl: 22
        case .custom(let pointSize, _, _): pointSize
        }
    }

    var containerSize: CGFloat {
        switch self {
        case .xs: 16
        case .sm: 20
        case .md: 24
        case .lg: 30
        case .xl: 44
        case .custom(_, let containerSize, _): containerSize
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .xs: 4
        case .sm: 5
        case .md: 6
        case .lg: 8
        case .xl: 12
        case .custom(_, _, let corner): corner
        }
    }
}

/// 图标视觉呈现风格
enum AppIconStyle: Equatable {
    /// 裸图标：透明背景，在固定方格内严格几何居中
    case plain
    /// 微质感底座：依从当前主题风格的半透明微底色 + 发丝微边框
    case subtleContainer
    /// 彩色徽章：柔和浅色背景 + 同色系微边框（如设置分类色）
    case badge(Color)
    /// 纯色实心底座：高反差实体底座（如苹果系统设置选中态或突出高亮）
    case solid(fill: Color, foreground: Color = .white)
}

/// 统一的图标渲染视图组件
struct AppIcon: View {
    let systemName: String
    var size: AppIconSize = .md
    var style: AppIconStyle = .plain
    var foregroundColor: Color? = nil
    var opticalYOffset: CGFloat = 0

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    var body: some View {
        let _ = themeRevision
        ZStack(alignment: .center) {
            containerBackdrop

            Image(appSymbol: systemName, pointSize: size.pointSize)
                .foregroundStyle(resolvedForeground)
                .offset(y: opticalYOffset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .frame(width: size.containerSize, height: size.containerSize)
        .contentShape(PanelChromeShape(role: .control, corner: size.cornerRadius))
    }

    // MARK: - Subviews

    @ViewBuilder
    private var containerBackdrop: some View {
        switch style {
        case .plain:
            Color.clear
        case .subtleContainer:
            PanelChromeShape(role: .control, corner: size.cornerRadius)
                .fill(PanelDesign.bgHighlight)
                .overlay(
                    PanelChromeShape(role: .control, corner: size.cornerRadius)
                        .strokeBorder(PanelDesign.borderSubtle, lineWidth: 0.8)
                )
        case .badge(let badgeColor):
            PanelChromeShape(role: .control, corner: size.cornerRadius)
                .fill(badgeColor.opacity(0.14))
                .overlay(
                    PanelChromeShape(role: .control, corner: size.cornerRadius)
                        .strokeBorder(badgeColor.opacity(0.28), lineWidth: 0.8)
                )
        case .solid(let fill, _):
            PanelChromeShape(role: .control, corner: size.cornerRadius)
                .fill(fill)
                .overlay(
                    PanelChromeShape(role: .control, corner: size.cornerRadius)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                )
        }
    }

    // MARK: - Color Resolution

    private var resolvedForeground: Color {
        if let foregroundColor {
            return foregroundColor
        }
        switch style {
        case .plain:
            return PanelDesign.textMuted
        case .subtleContainer:
            return PanelDesign.textPrimary
        case .badge(let color):
            return color
        case .solid(_, let fg):
            return fg
        }
    }
}
