import AppKit
import PastePlusCore
import SwiftUI

// MARK: - 樱花矢量印记

/// 五瓣樱花矢量印记：用于樱花主题横杆两端端帽、悬浮工具条微徽记与选中卡片压纹水印。
struct SakuraBlossomMark: View {
    var size: CGFloat
    var petalFill: Color
    var petalStroke: Color? = nil
    var centerFill: Color? = nil
    var coreFill: Color? = nil

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 24
            let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)

            var unitPetal = Path()
            unitPetal.move(to: CGPoint(x: 0, y: 0))
            unitPetal.addCurve(
                to: CGPoint(x: -0.9 * scale, y: -9.5 * scale),
                control1: CGPoint(x: -2.4 * scale, y: -3.4 * scale),
                control2: CGPoint(x: -3.4 * scale, y: -7.6 * scale)
            )
            unitPetal.addLine(to: CGPoint(x: 0, y: -7.9 * scale))
            unitPetal.addLine(to: CGPoint(x: 0.9 * scale, y: -9.5 * scale))
            unitPetal.addCurve(
                to: CGPoint(x: 0, y: 0),
                control1: CGPoint(x: 3.4 * scale, y: -7.6 * scale),
                control2: CGPoint(x: 2.4 * scale, y: -3.4 * scale)
            )
            unitPetal.closeSubpath()

            for step in 0..<5 {
                let angle = CGFloat(step) * (2 * .pi / 5)
                var transform = CGAffineTransform(translationX: center.x, y: center.y)
                transform = transform.rotated(by: angle)
                let rotated = unitPetal.applying(transform)
                context.fill(rotated, with: .color(petalFill))
                if let petalStroke {
                    context.stroke(
                        rotated,
                        with: .color(petalStroke),
                        style: StrokeStyle(lineWidth: max(0.5, 0.65 * scale), lineJoin: .round)
                    )
                }
            }

            if let centerFill {
                let r = 2.2 * scale
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(centerFill))
            }
            if let coreFill {
                let r = 0.85 * scale
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(coreFill))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// 单枚微樱瓣轮廓：用于横杆间隙的克制点缀，完全避开卡片正文区域。
private struct SakuraPetalMark: View {
    var size: CGFloat = 7
    var fill: Color
    var degrees: Double

    var body: some View {
        Canvas { context, canvasSize in
            let sx = canvasSize.width / 12
            let sy = canvasSize.height / 12
            var petal = Path()
            petal.move(to: CGPoint(x: 6 * sx, y: 11 * sy))
            petal.addCurve(
                to: CGPoint(x: 5.1 * sx, y: 1.4 * sy),
                control1: CGPoint(x: 2.6 * sx, y: 8.2 * sy),
                control2: CGPoint(x: 2.2 * sx, y: 3.6 * sy)
            )
            petal.addLine(to: CGPoint(x: 6 * sx, y: 3.0 * sy))
            petal.addLine(to: CGPoint(x: 6.9 * sx, y: 1.4 * sy))
            petal.addCurve(
                to: CGPoint(x: 6 * sx, y: 11 * sy),
                control1: CGPoint(x: 9.8 * sx, y: 3.6 * sy),
                control2: CGPoint(x: 9.4 * sx, y: 8.2 * sy)
            )
            petal.closeSubpath()
            context.fill(petal, with: .color(fill))
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(degrees))
        .opacity(0.76)
        .allowsHitTesting(false)
    }
}

// MARK: - 横杆

/// 横杆的金属质感：顶部高光、底部压暗；樱花主题切换为温润的樱木玫瑰金缎面。
///
/// 用函数而不是静态常量，避免 Swift 6 对非 Sendable 静态属性的并发检查。
private func clotheslineMetalGradient(isSakura: Bool) -> LinearGradient {
    LinearGradient(
        colors: isSakura
            ? PanelDesign.SakuraClothesline.rodGradientColors
            : [Color(white: 0.97), Color(white: 0.80), Color(white: 0.56)],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// 横杆的一格。
///
/// 横杆不再是一块与内容等宽的大画布，而是随每个格子一起铺设：
/// 格子由 `LazyHStack` 懒创建、滚出视口即回收，横杆的绘制成本因此只与可见格子数有关，
/// 与历史条数无关。相邻格子首尾相接，视觉上是一整根杆子。
struct ClotheslineRodSegment: View {
    var showsSakuraPetal = false
    var sakuraPetalAboveRod = true

    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        let isSakura = PanelDesign.isSakuraClothesline
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                Rectangle()
                    .fill(clotheslineMetalGradient(isSakura: isSakura))
                    .frame(height: ClotheslineLayout.rodThickness)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(isSakura ? PanelDesign.SakuraClothesline.rodTopHighlight : Color.white.opacity(0.85))
                            .frame(height: isSakura ? 0.7 : 0.5)
                    }
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(isSakura ? PanelDesign.SakuraClothesline.rodBottomCrease : Color.black.opacity(0.28))
                            .frame(height: isSakura ? 0.7 : 0.5)
                    }
                // 横杆投在卡片上沿与间隙里的细长阴影。
                LinearGradient(
                    colors: [
                        isSakura ? PanelDesign.SakuraClothesline.rodShadow : Color.black.opacity(0.20),
                        (isSakura ? PanelDesign.SakuraClothesline.rodShadow : Color.black).opacity(0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: isSakura ? 9 : 8)
            }
            .padding(.top, CGFloat(ClotheslineLayout.rodInset))

            if isSakura && showsSakuraPetal {
                SakuraPetalMark(
                    size: 7.5,
                    fill: sakuraPetalAboveRod
                        ? PanelDesign.SakuraClothesline.gapPetalLight
                        : PanelDesign.SakuraClothesline.gapPetalDeep,
                    degrees: sakuraPetalAboveRod ? -24 : 38
                )
                .padding(.trailing, 2)
                .padding(
                    .top,
                    sakuraPetalAboveRod
                        ? max(1, CGFloat(ClotheslineLayout.rodInset) - 6.5)
                        : CGFloat(ClotheslineLayout.rodInset + ClotheslineLayout.rodThickness) + 1
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}

/// 横杆两端的端帽，告诉用户列表从哪里开始、到哪里结束。
struct ClotheslineRodEnd: View {
    var isLeading: Bool

    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        let isSakura = PanelDesign.isSakuraClothesline
        let finialHalf: CGFloat = isSakura ? 9 : 7
        ZStack(alignment: isLeading ? .topLeading : .topTrailing) {
            ClotheslineRodSegment()
            ClotheslineRodFinial()
                .padding(isLeading ? .leading : .trailing, isSakura ? 2 : 4)
                .padding(
                    .top,
                    CGFloat(ClotheslineLayout.rodInset + ClotheslineLayout.rodThickness / 2) - finialHalf
                )
        }
        .frame(
            width: isLeading ? ClotheslineLayout.leadingPadding : ClotheslineLayout.trailingPadding,
            height: ClotheslineLayout.railHeight,
            alignment: .top
        )
        .allowsHitTesting(false)
    }
}

private struct ClotheslineRodFinial: View {
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        if PanelDesign.isSakuraClothesline {
            SakuraBlossomMark(
                size: 18,
                petalFill: PanelDesign.SakuraClothesline.finialPetalFill,
                petalStroke: PanelDesign.SakuraClothesline.finialPetalStroke,
                centerFill: PanelDesign.SakuraClothesline.finialCenter,
                coreFill: PanelDesign.SakuraClothesline.finialCore
            )
            .shadow(color: PanelDesign.SakuraClothesline.finialShadow, radius: 2.5, x: 0, y: 1.5)
        } else {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.98), Color(white: 0.60)],
                        center: UnitPoint(x: 0.35, y: 0.3),
                        startRadius: 0,
                        endRadius: 9
                    )
                )
                .frame(width: 14, height: 14)
                .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.25), radius: 2, x: 0, y: 1)
        }
    }
}

// MARK: - 夹子

/// 木夹子：骑在横杆上，下颚夹住卡片顶部。
///
/// 选中时夹子换成强调色，这是整排卡片里最醒目的选中信号；
/// 樱花主题下未选中采用哑光浅樱木粉漆，选中切换为深绯樱漆并点亮珠白花蕊点。
struct ClotheslinePeg: View {
    var isSelected: Bool

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    /// 夹子高度。上端露出横杆，下端夹住卡片。
    static let height: CGFloat = 32
    /// 夹子顶端高出横杆中线的距离，用于摆放时抵消。
    static let overhang: CGFloat = 9

    var body: some View {
        let _ = themeRevision
        let isSakura = PanelDesign.isSakuraClothesline
        ZStack {
            RoundedRectangle(cornerRadius: isSakura ? 3.5 : 3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: woodColors(isSakura: isSakura),
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            // 下颚的缝。
            Rectangle()
                .fill(cleftColor(isSakura: isSakura))
                .frame(width: 1, height: 14)
                .offset(y: 9)
            // 弹簧。
            Circle()
                .strokeBorder(ringColor(isSakura: isSakura), lineWidth: 1.3)
                .frame(width: 6, height: 6)
                .offset(y: -3)
            if isSakura && isSelected {
                Circle()
                    .fill(PanelDesign.SakuraClothesline.pegSelectedCore)
                    .frame(width: 2, height: 2)
                    .offset(y: -3)
            }
        }
        .frame(width: 13, height: Self.height)
        .overlay(
            RoundedRectangle(cornerRadius: isSakura ? 3.5 : 3, style: .continuous)
                .stroke(borderColor(isSakura: isSakura), lineWidth: isSakura ? 0.6 : 0.5)
        )
        .shadow(
            color: shadowColor(isSakura: isSakura),
            radius: isSakura && isSelected ? 2.5 : 1.5,
            x: 0,
            y: isSakura && isSelected ? 1.5 : 1
        )
    }

    private func woodColors(isSakura: Bool) -> [Color] {
        if isSakura {
            return isSelected
                ? PanelDesign.SakuraClothesline.pegSelectedColors
                : PanelDesign.SakuraClothesline.pegIdleColors
        }
        if isSelected {
            return [PanelDesign.accent, PanelDesign.accent.opacity(0.72)]
        }
        return [
            Color(red: 0.91, green: 0.76, blue: 0.54),
            Color(red: 0.74, green: 0.54, blue: 0.32)
        ]
    }

    private func ringColor(isSakura: Bool) -> Color {
        guard isSakura else { return Color(white: 0.30) }
        return isSelected
            ? PanelDesign.SakuraClothesline.pegSelectedRing
            : PanelDesign.SakuraClothesline.pegIdleRing
    }

    private func cleftColor(isSakura: Bool) -> Color {
        guard isSakura else { return Color.black.opacity(0.30) }
        return isSelected
            ? PanelDesign.SakuraClothesline.pegSelectedCleft
            : PanelDesign.SakuraClothesline.pegIdleCleft
    }

    private func borderColor(isSakura: Bool) -> Color {
        guard isSakura else { return Color.black.opacity(0.30) }
        return isSelected
            ? PanelDesign.SakuraClothesline.pegSelectedBorder
            : PanelDesign.SakuraClothesline.pegIdleBorder
    }

    private func shadowColor(isSakura: Bool) -> Color {
        guard isSakura else { return Color.black.opacity(0.30) }
        return isSelected
            ? PanelDesign.SakuraClothesline.pegSelectedShadow
            : PanelDesign.SakuraClothesline.pegIdleShadow
    }
}

// MARK: - 悬挂的卡片

/// 夹在横杆上的一张卡片（含夹子）。只负责外观，状态都由调用方传入。
///
/// 旋转以夹子与横杆的接触点为轴，因此晃动时夹子留在横杆上，卡片绕它摆动。
/// 阴影画在单独的底板形状上，而不是整张卡片上：
/// 对带文字、图片的复杂内容直接加 `.shadow` 会让系统逐帧离屏渲染整张卡片。
struct ClotheslineHangingCard<Content: View>: View {
    var isSelected: Bool
    var isHovering: Bool
    var isPressed: Bool
    var angle: Double
    var fill: Color?
    var edgeColor: Color?
    /// 所属收藏夹的颜色，卡片顶边画成色带。
    var groupColors: [Int]
    /// 收藏夹卡片：后面错开露出两张纸边，像夹着一叠纸。
    var stackTint: Color?
    /// 多选模式下的勾选状态；不在多选模式时为空，不显示勾选圈。
    var checkState: Bool?
    var content: Content

    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    @ObservedObject private var backdropStore = PanelBackdropImageStore.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var themeRevision: UInt { themeController.revision }

    init(
        isSelected: Bool = false,
        isHovering: Bool = false,
        isPressed: Bool = false,
        angle: Double = 0,
        fill: Color? = nil,
        edgeColor: Color? = nil,
        groupColors: [Int] = [],
        stackTint: Color? = nil,
        checkState: Bool? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.isSelected = isSelected
        self.isHovering = isHovering
        self.isPressed = isPressed
        self.angle = angle
        self.fill = fill
        self.edgeColor = edgeColor
        self.groupColors = groupColors
        self.stackTint = stackTint
        self.checkState = checkState
        self.content = content()
    }

    /// 以横杆中线为原点的组高度：夹子下沿之前的空隙 + 卡片。
    static var groupHeight: CGFloat {
        CGFloat(ClotheslineLayout.rodThickness / 2 + ClotheslineLayout.hangGap + ClotheslineLayout.cardHeight)
    }

    var body: some View {
        let _ = themeRevision
        ZStack(alignment: .top) {
            if let stackTint {
                stackSheets(tint: stackTint)
                    .padding(.top, CGFloat(ClotheslineLayout.rodThickness / 2 + ClotheslineLayout.hangGap))
            }
            card
                .padding(.top, CGFloat(ClotheslineLayout.rodThickness / 2 + ClotheslineLayout.hangGap))
            ClotheslinePeg(isSelected: isSelected || checkState == true)
                .offset(y: -ClotheslinePeg.overhang)
        }
        .frame(width: ClotheslineLayout.cardWidth, height: Self.groupHeight, alignment: .top)
        .scaleEffect(scale, anchor: .top)
        .rotationEffect(.degrees(angle), anchor: .top)
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let isSakura = PanelDesign.isSakuraClothesline
        let isHighlighted = isSelected || checkState == true
        let usesCustomBackdrop = fill == nil && backdropStore.isActive && !reduceTransparency
        return VStack(spacing: 0) {
            // 夹子压在卡片顶部，内容从夹子下沿开始。
            // 头部自带 10pt 上边距，这里只补足剩余部分。
            Color.clear.frame(height: ClotheslineLayout.pegClearance - 9)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: ClotheslineLayout.cardWidth, height: ClotheslineLayout.cardHeight)
        .background {
            ZStack(alignment: .top) {
                if usesCustomBackdrop {
                    ViewportBackdropSurface(
                        shape: shape,
                        coordinateSpaceName: ClotheslineCoordinateSpace.root,
                        scrimColor: PanelDesign.cardFill,
                        isDark: PanelDesign.isDark,
                        counterRotation: .degrees(angle),
                        counterScale: scale
                    )
                }
                if isSakura && fill == nil && isHighlighted {
                    SakuraBlossomMark(
                        size: 28,
                        petalFill: PanelDesign.SakuraClothesline.cardWatermark
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 6)
                    .padding(.bottom, 22)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            // 色带避开夹子，贴着卡片顶边。
            GroupMembershipStripe(colorIndexes: groupColors)
                .padding(.horizontal, 10)
                .padding(.top, 3)
        }
        .overlay(alignment: .topTrailing) {
            if let checkState {
                MultiSelectCheckmark(isChecked: checkState)
                    .padding(.top, 8)
                    .padding(.trailing, 8)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(borderColor, lineWidth: borderWidth))
        .overlay {
            if isSakura && isHighlighted {
                RoundedRectangle(cornerRadius: 11.5, style: .continuous)
                    .stroke(PanelDesign.SakuraClothesline.cardSelectedHalo, lineWidth: 3)
                    .padding(-1.5)
                    .allowsHitTesting(false)
            }
        }
        .background(
            shape
                .fill(fill ?? PanelDesign.cardFill)
                .shadow(
                    color: shadowColor,
                    radius: shadowRadius,
                    x: PanelDesign.usesHardShadow ? 3 : 0,
                    y: shadowOffsetY
                )
        )
    }

    /// 收藏夹卡片后面错开的两张纸。
    private func stackSheets(tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack(alignment: .top) {
            shape
                .fill(PanelDesign.cardFill)
                .overlay(shape.strokeBorder(tint.opacity(0.35), lineWidth: 1))
                .frame(width: ClotheslineLayout.cardWidth - 14, height: ClotheslineLayout.cardHeight)
                .offset(x: 7, y: 8)
                .rotationEffect(.degrees(3), anchor: .top)
            shape
                .fill(PanelDesign.cardFill)
                .overlay(shape.strokeBorder(tint.opacity(0.5), lineWidth: 1))
                .frame(width: ClotheslineLayout.cardWidth - 6, height: ClotheslineLayout.cardHeight)
                .offset(x: -4, y: 4)
                .rotationEffect(.degrees(-2), anchor: .top)
        }
        .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 3)
    }

    private var scale: CGFloat {
        if isPressed { return 0.985 }
        return isHovering ? 1.04 : 1
    }

    private var borderColor: Color {
        if isSelected || checkState == true { return PanelDesign.accent }
        if let edgeColor { return edgeColor }
        return PanelDesign.isSakuraClothesline ? PanelDesign.SakuraClothesline.cardBorder : PanelDesign.hairline
    }

    private var borderWidth: CGFloat {
        isSelected || checkState == true ? PanelDesign.selectionBorderWidth : 1
    }

    /// 只有选中会加重阴影。悬停只做放大与摆正：滚轮滚动时光标下的卡片接连进出悬停，
    /// 每张都跟着加深阴影会在整排卡片下拖出一片大阴影。
    private var isRaised: Bool { isSelected }

    private var shadowRadius: CGFloat {
        if PanelDesign.usesHardShadow { return 0 }
        return isRaised ? 14 : 8
    }

    private var shadowOffsetY: CGFloat {
        PanelDesign.usesHardShadow ? 3 : 5
    }

    /// 透明背景下卡片直接浮在桌面上，阴影要比标准面板里重一些才托得住轮廓。
    private var shadowColor: Color {
        if PanelDesign.usesHardShadow {
            return PanelDesign.cardShadow(isSelected: isSelected)
        }
        if PanelDesign.isSakuraClothesline {
            return PanelDesign.SakuraClothesline.cardShadow(isRaised: isRaised)
        }
        return Color.black.opacity(isRaised ? 0.34 : 0.24)
    }
}

// MARK: - 一格（横杆 + 卡片 + 交互层）

/// 一格里需要上层处理的动作。
///
/// 打包成一个值传给每个格子，格子本身不依赖面板视图，
/// 这样滚动列表可以用 `Equatable` 跳过无关刷新。
struct ClotheslineSlotActions {
    /// 单击卡片，带上按下时的修饰键。
    var select: (HistoryPanelItem, NSEvent.ModifierFlags) -> Void
    /// 双击：粘贴，或打开收藏夹网格。
    var activate: (HistoryPanelItem) -> Void
    /// 打开的收藏夹网格气泡的内容和关闭。
    var folderPopover: () -> AnyView
    var closeFolder: () -> Void
    /// 网格气泡弹出的方向：面板贴在底部时向上，贴在顶部时向下。
    var folderArrowEdge: Edge
    var dragBegan: (HistoryPanelItem) -> Void
    var dragEnded: (HistoryPanelItem, NSPoint, NSDragOperation) -> Void
    var dragFailed: () -> Void
    var dragEndReason: (ClotheslineDropPolicy.EndReason) -> Void
    var contextMenuItems: (HistoryPanelItem) -> [NSMenuItem]
    /// 靠近列表末尾时请求下一页。
    var loadMore: () -> Void
}

/// 滚动列表里的一格。悬停、按下、入场摆动都是这一格自己的状态，
/// 不会把整排卡片一起拖去重绘。
struct ClotheslineSlotView: View {
    let item: HistoryPanelItem
    let isSelected: Bool
    /// 所属收藏夹的颜色。
    let groupColors: [Int]
    /// 多选模式下的勾选状态，不在多选模式时为空。
    let checkState: Bool?
    /// 收藏夹卡片的网格是否打开。
    let isFolderOpen: Bool
    /// 网格气泡是否挂在这张卡片上。
    let isFolderAnchor: Bool
    let isLifted: Bool
    let liftRotation: Double
    let isNearEnd: Bool
    /// 入场动画是否仍在进行。变为 false 时（到时或用户点了卡片）立即收住摆动。
    let playsIntro: Bool
    let actions: ClotheslineSlotActions

    @State private var isHovering = false
    @State private var isPressed = false
    /// 入场摆动是否已经落定。不需要入场动画的格子一创建就是落定状态，
    /// 避免滚动时新出现的卡片先闪一下偏转角。
    @State private var hasSettled: Bool
    /// 入场被提前收住。只用来让角度产生一个看不见的变化，好让收住的弹簧接管仍在进行的摆动。
    @State private var isIntroCut = false
    /// 错开入场的延时任务。收住入场时取消，还没开始摆的卡片不再摆。
    @State private var introTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    init(
        item: HistoryPanelItem,
        isSelected: Bool,
        groupColors: [Int] = [],
        checkState: Bool? = nil,
        isFolderOpen: Bool = false,
        isFolderAnchor: Bool = false,
        isLifted: Bool,
        liftRotation: Double,
        playsIntro: Bool,
        isNearEnd: Bool,
        actions: ClotheslineSlotActions
    ) {
        self.item = item
        self.isSelected = isSelected
        self.groupColors = groupColors
        self.checkState = checkState
        self.isFolderOpen = isFolderOpen
        self.isFolderAnchor = isFolderAnchor
        self.isLifted = isLifted
        self.liftRotation = liftRotation
        self.isNearEnd = isNearEnd
        self.playsIntro = playsIntro
        self.actions = actions
        _hasSettled = State(initialValue: !playsIntro)
    }

    /// 由卡片标识派生的稳定种子：同一张卡片永远是同一个姿态。
    private var seed: UInt32 {
        let bytes = item.stableUUID.uuid
        var value = UInt32(bytes.0) << 24
        value |= UInt32(bytes.1) << 16
        value |= UInt32(bytes.2) << 8
        value |= UInt32(bytes.3)
        return value
    }

    private var restingAngle: Double {
        ClotheslineLayout.restingAngle(seed: seed)
    }

    /// 入场时的额外偏转，左右交替，落定后消失。
    private var introKick: Double {
        seed % 2 == 0 ? 8 : -8
    }

    /// 悬停和选中时卡片摆正，其余时候保持各自的随性角度。
    private var angle: Double {
        if isLifted { return liftRotation }
        if !hasSettled { return restingAngle + introKick }
        let angle = (isHovering || isSelected) ? restingAngle * 0.15 : restingAngle
        // 值不变 SwiftUI 不会发起新动画，进行中的入场摆动也就收不住；
        // 加一个肉眼不可见的偏移，让收住的弹簧接管并保留当前速度。
        return isIntroCut ? angle + 0.001 : angle
    }

    var body: some View {
        let _ = themeRevision
        // 一次重绘里只解析一次颜色信息。
        let info = item.colorInfo
        ZStack(alignment: .top) {
            ClotheslineRodSegment(
                showsSakuraPetal: seed.isMultiple(of: 2),
                sakuraPetalAboveRod: (seed / 2).isMultiple(of: 2)
            )

            ClotheslineHangingCard(
                isSelected: isSelected,
                isHovering: isHovering,
                isPressed: isPressed,
                angle: angle,
                fill: info?.fill,
                edgeColor: info.map { $0.ink.opacity(0.28) },
                groupColors: groupColors,
                stackTint: item.groupSummary.map { ClipboardGroupColors.color($0.group.colorIndex) },
                checkState: checkState
            ) {
                HistoryItemCardContent(item: item, colorInfo: info)
                    .environment(\.historyGroupExpanded, isFolderOpen)
            }
            // 组的原点是横杆中线，夹子和卡片绕它摆动。
            .padding(.top, CGFloat(ClotheslineLayout.rodInset + ClotheslineLayout.rodThickness / 2))
            .opacity(isLifted ? 0.35 : 1)

            // 拖拽源只覆盖卡片本体，不随卡片旋转：偏转角很小，命中区差异可以忽略。
            ClotheslineDragSourceView(
                // 多选模式下卡片只能勾选，不能拖出。
                record: checkState == nil ? item.pasteRecord : nil,
                clickID: item.stableUUID,
                onSelect: { modifiers in actions.select(item, modifiers) },
                onDoubleTap: { actions.activate(item) },
                onDragBegan: { actions.dragBegan(item) },
                onDragEnded: { point, operation in
                    actions.dragEnded(item, point, operation)
                },
                onDragEndReason: { reason in
                    actions.dragEndReason(reason)
                },
                contextMenuItems: { actions.contextMenuItems(item) },
                onHoverChange: { hovering in setHovering(hovering) },
                onPressChange: { pressed in setPressed(pressed) },
                onDragFailed: { actions.dragFailed() }
            )
            .frame(width: ClotheslineLayout.cardWidth, height: ClotheslineLayout.cardHeight)
            // 气泡只挂在需要弹出的那张卡片上：每张卡片都挂 popover 会给每一格多建一套展示宿主。
            .background {
                if isFolderAnchor {
                    Color.clear
                        .popover(isPresented: folderPresented, arrowEdge: actions.folderArrowEdge) {
                            actions.folderPopover()
                        }
                }
            }
            .padding(.top, CGFloat(ClotheslineLayout.cardTop))
        }
        .frame(width: ClotheslineLayout.cardPitch, height: ClotheslineLayout.railHeight, alignment: .top)
        .animation(reduceMotion ? nil : swingAnimation, value: isSelected)
        .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isLifted)
        .onAppear {
            if isNearEnd { actions.loadMore() }
            playIntroIfNeeded()
        }
        .onChange(of: playsIntro) {
            if playsIntro {
                replayIntro()
            } else {
                cutIntro()
            }
        }
        .onDisappear {
            introTask?.cancel()
            introTask = nil
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityHint(item.accessibilityHint)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var folderPresented: Binding<Bool> {
        Binding(
            get: { isFolderAnchor },
            set: { presented in if !presented { actions.closeFolder() } }
        )
    }

    private var swingAnimation: Animation {
        .spring(response: 0.26, dampingFraction: 0.72)
    }

    /// 入场摆动。用 `.spring` 而不是 `interpolatingSpring`：前者遇到同一属性上的
    /// 新弹簧会被接替并保留速度，收住入场时才能立刻接管，而不是叠加着继续摆。
    private static let introAnimation = Animation.spring(response: 0.5, dampingFraction: 0.5)
    /// 收住入场摆动：临界阻尼，很快停稳且不回弹。
    private static let introCutAnimation = Animation.spring(response: 0.2, dampingFraction: 1)

    private func setHovering(_ value: Bool) {
        guard isHovering != value else { return }
        if reduceMotion {
            isHovering = value
        } else {
            withAnimation(swingAnimation) { isHovering = value }
        }
    }

    private func setPressed(_ value: Bool) {
        guard isPressed != value else { return }
        if reduceMotion {
            isPressed = value
        } else {
            withAnimation(PanelDesign.pressAnimation) { isPressed = value }
        }
    }

    /// 入场时卡片从偏转位置晃回静止角度。
    ///
    /// 延迟按种子错开，整排卡片先后落下，而不是同时抖一下。
    /// 延迟用可取消的任务而不是 `.delay`：收住入场时，还没开始摆的卡片直接落定。
    private func playIntroIfNeeded() {
        guard !hasSettled else { return }
        guard !reduceMotion, playsIntro else {
            hasSettled = true
            return
        }
        let delay = Double(seed % 7) * 0.03
        introTask?.cancel()
        introTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            withAnimation(Self.introAnimation) {
                hasSettled = true
            }
        }
    }

    /// 面板再次打开：卡片视图是复用的，把姿态瞬间拨回偏转位置，再晃回静止角度。
    /// 面板刚才是隐藏的，拨回这一下看不见。
    private func replayIntro() {
        guard !reduceMotion else { return }
        introTask?.cancel()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hasSettled = false
            isIntroCut = false
        }
        playIntroIfNeeded()
    }

    /// 收住入场摆动：尚未开始的直接落定，正在摆的由临界阻尼弹簧接管，很快停稳。
    private func cutIntro() {
        introTask?.cancel()
        introTask = nil
        guard !reduceMotion else {
            hasSettled = true
            return
        }
        guard !isIntroCut else { return }
        withAnimation(Self.introCutAnimation) {
            hasSettled = true
            isIntroCut = true
        }
    }
}

/// 最近一次由鼠标点击发起的选中。
@MainActor
final class ClotheslinePointerSelection {
    var itemID: HistoryPanelItemID?
}

// MARK: - 空状态

/// 没有记录时挂在横杆上的一张空白提示卡。
struct ClotheslineEmptyCard: View {
    var symbol: String
    var title: String
    var detail: String

    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        ClotheslineHangingCard(angle: -1.2) {
            VStack(spacing: 8) {
                Image(appSymbol: symbol)
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(PanelDesign.textMuted)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PanelDesign.textPrimary)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(PanelDesign.textMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - 滚动列表

/// 晾衣架的滚动列表：横杆 + 一排卡片。
///
/// 单独成视图并实现 `Equatable`：面板根视图会因为搜索框输入、检查器表单、
/// 拖拽状态等与列表无关的状态变化而重算，列表只在记录、选中、拖起、
/// 入场标记这几项真正变化时才重算。比较时有意忽略 `actions`，
/// 动作里捕获的都是引用类型或状态存储，旧闭包依然有效。
struct ClotheslineRailView: View, Equatable {
    let items: [HistoryPanelItem]
    let selectedItemID: HistoryPanelItemID?
    /// 每条记录的收藏夹颜色。
    let groupColors: [UUID: [Int]]
    /// 多选模式下勾选的记录；不在多选模式时为空。
    let checkedRecordIDs: Set<UUID>?
    /// 网格打开的收藏夹，和气泡挂在哪张卡片上。
    let openFolderID: UUID?
    let folderAnchorID: HistoryPanelItemID?
    let liftedItemID: HistoryPanelItemID?
    let liftedRotation: Double
    let playsIntro: Bool
    /// 结果换代序号，变化时列表回到起点。
    let resultsRevision: Int
    /// 面板展示序号。变化时回到最新一张；列表本身不重建，卡片视图复用。
    let presentationID: Int
    let emptySymbol: String
    let emptyTitle: String
    let emptyDetail: String
    let actions: ClotheslineSlotActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 鼠标点中的卡片。用引用盒子而不是普通状态，记录它不会触发重绘。
    @State private var pointerSelection = ClotheslinePointerSelection()

    /// 横杆起点端帽的滚动标识。
    static let startID = "clothesline.rail.start"

    nonisolated static func == (lhs: ClotheslineRailView, rhs: ClotheslineRailView) -> Bool {
        lhs.selectedItemID == rhs.selectedItemID
            && lhs.groupColors == rhs.groupColors
            && lhs.checkedRecordIDs == rhs.checkedRecordIDs
            && lhs.openFolderID == rhs.openFolderID
            && lhs.folderAnchorID == rhs.folderAnchorID
            && lhs.liftedItemID == rhs.liftedItemID
            && lhs.liftedRotation == rhs.liftedRotation
            && lhs.playsIntro == rhs.playsIntro
            && lhs.resultsRevision == rhs.resultsRevision
            && lhs.presentationID == rhs.presentationID
            && lhs.emptySymbol == rhs.emptySymbol
            && lhs.emptyTitle == rhs.emptyTitle
            && lhs.emptyDetail == rhs.emptyDetail
            && lhs.items == rhs.items
    }

    var body: some View {
        if items.isEmpty {
            emptyRail
        } else {
            scrollingRail
        }
    }

    private var emptyRail: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                ClotheslineRodEnd(isLeading: true)
                ClotheslineRodSegment()
                ClotheslineRodEnd(isLeading: false)
            }
            ClotheslineEmptyCard(symbol: emptySymbol, title: emptyTitle, detail: emptyDetail)
                .padding(.top, CGFloat(ClotheslineLayout.rodInset + ClotheslineLayout.rodThickness / 2))
        }
        .frame(height: ClotheslineLayout.railHeight, alignment: .top)
    }

    /// 在选中动作外记下这是鼠标点击，选中变化时据此跳过滚动。
    private var pointerTrackingActions: ClotheslineSlotActions {
        var tracked = actions
        let pointerSelection = pointerSelection
        let select = actions.select
        tracked.select = { item, modifiers in
            pointerSelection.itemID = item.id
            select(item, modifiers)
        }
        return tracked
    }

    private func checkState(for item: HistoryPanelItem) -> Bool? {
        guard let checkedRecordIDs, let record = item.record else { return nil }
        return checkedRecordIDs.contains(record.id)
    }

    private var scrollingRail: some View {
        // 只有末尾几张卡片出现时才请求下一页，避免每张卡片出现都去问一次。
        let tail = Set(items.suffix(8).map(\.id))
        let slotActions = pointerTrackingActions
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 0) {
                    ClotheslineRodEnd(isLeading: true)
                        .id(ClotheslineRailView.startID)
                    ForEach(items) { item in
                        ClotheslineSlotView(
                            item: item,
                            isSelected: selectedItemID == item.id,
                            groupColors: item.record.flatMap { groupColors[$0.id] } ?? [],
                            checkState: checkState(for: item),
                            isFolderOpen: openFolderID != nil && item.groupSummary?.id == openFolderID,
                            isFolderAnchor: openFolderID != nil && folderAnchorID == item.id,
                            isLifted: liftedItemID == item.id,
                            liftRotation: liftedRotation,
                            playsIntro: playsIntro,
                            isNearEnd: tail.contains(item.id),
                            actions: slotActions
                        )
                        .id(item.id)
                    }
                    ClotheslineRodEnd(isLeading: false)
                }
                .frame(height: ClotheslineLayout.railHeight, alignment: .top)
            }
            .frame(height: ClotheslineLayout.railHeight)
            .onChange(of: presentationID) {
                // 重新打开面板：不带动画地回到起点，和窗口滑入同时完成。
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(ClotheslineRailView.startID, anchor: .leading)
                }
            }
            .onChange(of: resultsRevision) {
                // 新结果从头开始看；首项没变时选中不会变化，也要回到起点。
                guard let first = items.first?.id else { return }
                withAnimation(reduceMotion ? nil : PanelDesign.panelAnimation) {
                    proxy.scrollTo(first, anchor: .center)
                }
            }
            .onChange(of: selectedItemID) {
                let pointerSelectedID = pointerSelection.itemID
                pointerSelection.itemID = nil
                guard let selectedItemID else { return }
                // 鼠标点中的卡片本来就在眼前，不滚动；否则双击粘贴时
                // 第一下单击会先把卡片滚到中间，面板再收起。
                guard selectedItemID != pointerSelectedID else { return }
                // 键盘导航时把选中的卡片滚到可见区，
                // 否则工具条上的操作会作用在看不见的记录上。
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
}

/// 多选模式下卡片右上角的勾选圈。
struct MultiSelectCheckmark: View {
    var isChecked: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isChecked ? PanelDesign.accent : PanelDesign.bgElevated.opacity(0.92))
            Circle()
                .strokeBorder(isChecked ? PanelDesign.accent : PanelDesign.textDim, lineWidth: 1.5)
            if isChecked {
                Image(appSymbol: "checkmark", pointSize: 10)
                    .foregroundStyle(Color.white)
            }
        }
        .frame(width: 20, height: 20)
        .shadow(color: Color.black.opacity(0.18), radius: 2, x: 0, y: 1)
        .accessibilityHidden(true)
    }
}
