import AppKit
import SwiftUI

/// 晾衣架面板的根坐标系名称。
///
/// 命中区域需要换算到宿主视图坐标系，跨层级累加局部坐标不可靠，
/// 因此统一用命名坐标系测量。
enum ClotheslineCoordinateSpace {
    static let root = "clothesline.root"
}

/// 命中区域的类型。
///
/// 点击穿透与滚轮转发对不同区域的判断不一样：
/// 相纸由 SwiftUI 自己的横向滚动视图处理滚轮；
/// 工具条没有滚动能力，滚轮要转交给晾衣架；
/// 检查器浮层有自己的内容，滚轮不能抢。
enum ClotheslineHitRegionKind {
    /// 相纸本体。
    case content
    /// 工具条、横幅等没有自身滚动能力的控件。
    case control
    /// 浮层，例如检查器面板。
    case panel
}

/// 一块可命中区域。
struct ClotheslineHitRegion: Equatable {
    var rect: CGRect
    var kind: ClotheslineHitRegionKind
}

/// 透明面板的可命中区域登记表。
///
/// 视图负责把「真正有内容的区域」写进来，宿主视图在 AppKit 层读取它，
/// 命中之外的点不参与鼠标事件，事件穿透到下层窗口。
///
/// 登记的是 **SwiftUI 坐标**（左上原点、向下为正）。命中测试时把光标换算到
/// 同一坐标系再比较，不缓存换算结果：面板高度会随形态切换、换屏而变化。
@MainActor
final class ClotheslineHitRegionStore: ObservableObject {
    /// 相对 SwiftUI 根坐标系的区域集合。
    @Published private(set) var regions: [ClotheslineHitRegion] = []

    /// 区域变化时通知外部重新计算窗口的鼠标事件状态。
    var onRegionsChange: (() -> Void)?

    func update(_ regions: [ClotheslineHitRegion]) {
        guard self.regions != regions else { return }
        self.regions = regions
        onRegionsChange?()
    }
}

/// 只在「有实际内容」的区域响应鼠标命中的宿主视图。
///
/// 晾衣架面板是全透明的：视觉上看不见的空白区域不应该挡住下层应用的点击。
/// SwiftUI 的 `Color.clear` 仍会参与命中测试，因此这里在 AppKit 层接管：
/// 由视图提供可命中区域，命中之外的点返回 nil。
///
/// 注意：macOS 不做窗口的逐像素命中，`hitTest` 返回 nil 只会让事件被丢弃，
/// 并不会转交给下层应用。真正的点击穿透由窗口的 `ignoresMouseEvents` 完成，
/// 窗口层根据光标是否落在可命中区域来决定是否接收鼠标事件。
final class ClotheslineHostingView: NSHostingView<AnyView> {
    /// 可命中区域登记表。
    let regionStore: ClotheslineHitRegionStore

    init(rootView: AnyView, regionStore: ClotheslineHitRegionStore) {
        self.regionStore = regionStore
        super.init(rootView: rootView)
    }

    required init(rootView: AnyView) {
        self.regionStore = ClotheslineHitRegionStore()
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 上一次命中检测：同一个输入事件、同一个位置直接复用结果。
    ///
    /// 动画进行时 AppKit 每一帧都按光标位置重算一次光标样式，会调到这里；
    /// 光标停在卡片上时，每次都要穿过整棵 SwiftUI 视图树，入场摆动期间很费时。
    /// 真正的点击是一个新的事件，不会命中缓存。
    private struct HitTestCache {
        var point: NSPoint
        var eventTimestamp: TimeInterval
        weak var view: NSView?
        var isNil: Bool
    }

    private var hitTestCache: HitTestCache?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let timestamp = NSApp.currentEvent?.timestamp ?? -1
        if let cache = hitTestCache, cache.point == point, cache.eventTimestamp == timestamp {
            if cache.isNil { return nil }
            if let view = cache.view, view.window === window { return view }
        }
        let result = uncachedHitTest(point)
        hitTestCache = HitTestCache(point: point, eventTimestamp: timestamp, view: result, isNil: result == nil)
        return result
    }

    private func uncachedHitTest(_ point: NSPoint) -> NSView? {
        let regions = regionStore.regions
        // 没有登记任何区域时不做特殊处理，整块区域都可命中。
        guard !regions.isEmpty else {
            return super.hitTest(point)
        }
        // `point` 在父视图坐标系里，先换到自身坐标再与登记区域比较。
        let rootPoint = rootPoint(fromLocal: convert(point, from: superview))
        let isHit = regions.contains { $0.rect.contains(rootPoint) }
        // 落在可命中区域之外时返回 nil。
        guard isHit else {
            return nil
        }
        return super.hitTest(point)
    }

    /// 屏幕坐标是否落在可命中区域上。
    ///
    /// 窗口层用它决定是否接收鼠标事件：不在可命中区域上时，
    /// 整个窗口对鼠标事件透明，点击直接落到下层应用。
    func isInteractiveScreenPoint(_ screenPoint: NSPoint) -> Bool {
        regionKind(atScreenPoint: screenPoint) != nil
    }

    /// 屏幕坐标落在哪一类可命中区域上。
    ///
    /// 浮层盖在相纸与工具条之上，因此按浮层、工具条、相纸的顺序判定。
    private func regionKind(atScreenPoint screenPoint: NSPoint) -> ClotheslineHitRegionKind? {
        guard let window else { return nil }
        let point = rootPoint(fromLocal: convert(window.convertPoint(fromScreen: screenPoint), from: nil))
        var matched: ClotheslineHitRegionKind?
        for region in regionStore.regions {
            guard region.rect.contains(point) else { continue }
            switch region.kind {
            case .panel:
                return .panel
            case .control:
                matched = .control
            case .content:
                if matched == nil { matched = .content }
            }
        }
        return matched
    }

    /// 接管滚轮，把它转成晾衣架的横向滚动。
    ///
    /// - 工具条、横幅没有滚动能力，滚轮停在上面时转交给晾衣架。
    /// - 卡片区的横向滚动视图只响应横向增量：触控板横扫由 SwiftUI 自己处理，
    ///   但普通鼠标滚轮只有纵向增量，不转换的话鼠标用户根本滚不动。
    /// - 检查器浮层有自己的内容，不插手。
    ///
    /// 返回 true 表示事件已经被处理，调用方不应再把它传下去。
    func forwardScrollWheelOutsideHitRegions(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let point = rootPoint(fromLocal: convert(event.locationInWindow, from: nil))
        let kind = regionStore.regions
            .first { $0.rect.contains(point) }?
            .kind
        switch kind {
        case .control:
            return scrollHorizontally(with: event)
        case .content:
            // 有横向增量说明是触控板横扫或带横向滚轮的鼠标，交给 SwiftUI。
            guard abs(event.scrollingDeltaX) < 0.01 else { return false }
            return scrollHorizontally(with: event)
        case .panel, .none:
            return false
        }
    }

    /// 把自身坐标换算成登记区域使用的 SwiftUI 坐标（左上原点、向下为正）。
    ///
    /// `NSHostingView` 是翻转坐标系，自身坐标已经与 SwiftUI 一致；
    /// 若再按 AppKit 左下原点翻一次，命中区会上下颠倒：面板比内容高时，
    /// 顶部工具条整块落在命中区之外，点击直接穿透到桌面。
    private func rootPoint(fromLocal local: NSPoint) -> CGPoint {
        isFlipped ? local : CGPoint(x: local.x, y: bounds.height - local.y)
    }

    /// 手动推动内部的横向滚动视图。
    private func scrollHorizontally(with event: NSEvent) -> Bool {
        guard let scrollView = HorizontalWheelScrolling.scrollView(in: self) else { return false }
        return HorizontalWheelScrolling.scroll(scrollView, with: event)
    }
}

/// 横向卡片列表的滚轮换算，晾衣架与标准卡片栏共用。
@MainActor
enum HorizontalWheelScrolling {
    /// 用滚轮推动横向滚动视图；普通鼠标只有纵向增量，换算成横向。
    static func scroll(_ scrollView: NSScrollView, with event: NSEvent) -> Bool {
        let clipView = scrollView.contentView
        guard let documentView = clipView.documentView else { return false }
        // 横向增量为 0 说明是普通滚轮，此时用纵向增量驱动横向滚动。
        var delta = event.scrollingDeltaX
        if abs(delta) < 0.01 {
            delta = event.scrollingDeltaY
        }
        guard abs(delta) > 0.01 else { return false }
        // 非精确滚轮（普通鼠标）每格增量很小，放大后手感才接近触控板。
        if !event.hasPreciseScrollingDeltas {
            delta *= 10
        }

        let maxOffset = max(0, documentView.frame.width - clipView.bounds.width)
        var origin = clipView.bounds.origin
        // 增量为正表示内容向右 / 向下移动，视口原点反向移动：
        // 往下滚（纵向增量为负）对应列表向后（视口向右）。
        let target = min(max(origin.x - delta, 0), maxOffset)
        guard abs(target - origin.x) > 0.001 else { return true }
        origin.x = target
        clipView.scroll(to: origin)
        scrollView.reflectScrolledClipView(clipView)
        return true
    }

    /// 在视图树里找到承载卡片的横向滚动视图。
    ///
    /// 面板里可能还有别的滚动视图（检查器面板等），
    /// 因此只选内容确实比视口宽、真正能横向滚动的那个。
    static func scrollView(in view: NSView) -> NSScrollView? {
        // 不能要求 `hasHorizontalScroller`：滚动条隐藏（showsIndicators: false）时
        // SwiftUI 不一定保留横向滚动条，只认「内容确实比视口宽」。
        if let scrollView = view as? NSScrollView {
            let clipView = scrollView.contentView
            if let documentView = clipView.documentView,
               documentView.frame.width > clipView.bounds.width + 1 {
                return scrollView
            }
        }
        for subview in view.subviews {
            if let found = scrollView(in: subview) {
                return found
            }
        }
        return nil
    }
}

/// 收集可命中区域的偏好键。值是相对根坐标系的区域。
struct ClotheslineHitRegionKey: PreferenceKey {
    static let defaultValue: [ClotheslineHitRegion] = []

    static func reduce(value: inout [ClotheslineHitRegion], nextValue: () -> [ClotheslineHitRegion]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// 声明这块内容在透明面板里属于「可命中区域」。
    func clotheslineHitRegion(_ kind: ClotheslineHitRegionKind = .content) -> some View {
        modifier(ClotheslineHitRegionModifier(kind: kind))
    }
}

private struct ClotheslineHitRegionModifier: ViewModifier {
    let kind: ClotheslineHitRegionKind

    func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ClotheslineHitRegionKey.self,
                    value: [ClotheslineHitRegion(
                        rect: proxy.frame(in: .named(ClotheslineCoordinateSpace.root)),
                        kind: kind
                    )]
                )
            }
        )
    }
}
