import AppKit
import PastePlusCore
import SwiftUI

/// 统一加载设置页和状态栏使用的品牌图标资源。
@MainActor
enum PastePlusBrandAssets {
    static let menuBarTemplateImage: NSImage? = {
        guard let iconURL = Bundle.main.url(
            forResource: "MenuBarIconTemplate",
            withExtension: "png"
        ), let image = NSImage(contentsOf: iconURL) else {
            return nil
        }
        image.isTemplate = true
        return image
    }()
}

// MARK: - Themes

/// Complete semantic token set for a skin. Pages consume `PanelDesign`, never concrete colors.
struct ThemePalette {
    // 表面色可以被「表面不透明度」调整，因此是 var，见 `ThemeDefinition.applyingSurfaceSolidity`。
    var bgBase: Color
    var bgElevated: Color
    var bgHighlight: Color
    var bgHover: Color
    var bgSidebar: Color

    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color
    let textDim: Color

    let border: Color
    let borderSubtle: Color

    let accent: Color
    let accentSecondary: Color
    let accentForeground: Color
    let danger: Color
    let success: Color
    let warning: Color
    let kindText: Color
    let kindLink: Color
    let kindImage: Color
    let qrTint: Color

    let trayShadowOpacity: Double
    let trayShadowRadius: CGFloat
    let cardShadowSelectedOpacity: Double
    let cardShadowNormalOpacity: Double
    let elevatedShadowOpacity: Double

    let nsBgBase: NSColor
}

/// A skin can alter visual grammar as well as color. These values stay data-driven so a
/// future theme can opt into a new combination without branching in every feature view.
enum ThemeShapeStyle: Equatable {
    case rounded
    case chamfered
    case square
}

enum ThemeBorderStyle: Equatable {
    case single
    case signalCorners
    case specular
    case pixelBevel
}

enum ThemeButtonChrome: Equatable {
    case soft
    case technical
    case glass
    case pixel
    case brutal
}

enum ThemeBackdropStyle: Equatable {
    case plain
    case draftingGrid
    case liquidGlass
    case pixelGrid
    case sakuraWash
}

enum ThemeClotheslineStyle: Equatable {
    case classic
    case sakura
}

enum ThemeTypographyStyle: Equatable {
    case rounded
    case technical
    case system
    case pixel
    case brutal
}

enum ThemeMotionStyle: Equatable {
    case fluid
    case precise
    case stepped
    case brutal
}

struct ThemeMetrics {
    let panelCorner: CGFloat
    let cardCorner: CGFloat
    let controlCorner: CGFloat
    let toolbarIconSize: CGFloat
}

struct ThemeRecipe {
    let shape: ThemeShapeStyle
    let border: ThemeBorderStyle
    let buttonChrome: ThemeButtonChrome
    let backdrop: ThemeBackdropStyle
    let typography: ThemeTypographyStyle
    let motion: ThemeMotionStyle
    let metrics: ThemeMetrics
    var clothesline: ThemeClotheslineStyle = .classic
}

struct ThemeDefinition: Identifiable {
    let id: AppTheme
    let nameZh: String
    let nameEn: String
    let appearance: AppAppearance
    var palette: ThemePalette
    let recipe: ThemeRecipe
    /// 主题的表面是否半透明。半透明主题在设置里多一个「不透明度」滑块，每个主题各存一份。
    var supportsTranslucency = false

    var name: String { L(nameZh, nameEn) }

    /// 把半透明的表面色往实色推。不透明的颜色保持不变，0 时返回原样。
    @MainActor
    func applyingSurfaceSolidity(_ solidity: Double) -> ThemeDefinition {
        let solidity = ThemeSurfaceOpacity.clamped(solidity)
        guard supportsTranslucency, solidity > 0 else { return self }
        func solidify(_ color: Color) -> Color {
            guard let ns = NSColor(color).usingColorSpace(.sRGB), ns.alphaComponent < 1 else { return color }
            let alpha = ThemeSurfaceOpacity.alpha(Double(ns.alphaComponent), solidity: solidity)
            return Color(nsColor: ns.withAlphaComponent(CGFloat(alpha)))
        }
        var adjusted = self
        adjusted.palette.bgBase = solidify(palette.bgBase)
        adjusted.palette.bgElevated = solidify(palette.bgElevated)
        adjusted.palette.bgHighlight = solidify(palette.bgHighlight)
        adjusted.palette.bgHover = solidify(palette.bgHover)
        adjusted.palette.bgSidebar = solidify(palette.bgSidebar)
        return adjusted
    }
}

/// The single registry for installed skins. Add one identifier in Core and one definition here.
enum ThemeCatalog {
    private static let softRecipe = ThemeRecipe(
        shape: .rounded,
        border: .single,
        buttonChrome: .soft,
        backdrop: .plain,
        typography: .rounded,
        motion: .fluid,
        metrics: ThemeMetrics(
            panelCorner: 18,
            cardCorner: 12,
            controlCorner: 9,
            toolbarIconSize: 30
        )
    )

    static let ink = ThemeDefinition(
        id: .ink,
        nameZh: "暗夜墨色",
        nameEn: "Midnight Ink",
        appearance: .dark,
        palette: ThemePalette(
            bgBase: Color(hex: 0x0B0E14),
            bgElevated: Color(hex: 0x121722),
            bgHighlight: Color(hex: 0x1A2230),
            bgHover: Color(hex: 0x253044),
            bgSidebar: Color(hex: 0x0F131C),
            textPrimary: Color(hex: 0xEEF2F8),
            textSecondary: Color(hex: 0xC7D0DF),
            textMuted: Color(hex: 0x8390A3),
            textDim: Color(hex: 0x5F6B7C),
            border: Color(hex: 0x2D394D),
            borderSubtle: Color.white.opacity(0.075),
            accent: Color(hex: 0xBB9AF7),
            accentSecondary: Color(hex: 0x7AA2F7),
            accentForeground: Color(hex: 0x101624),
            danger: Color(hex: 0xFF7A90),
            success: Color(hex: 0x73D5A2),
            warning: Color(hex: 0xF5C76A),
            kindText: Color(hex: 0x78A9FF),
            kindLink: Color(hex: 0xA995FF),
            kindImage: Color(hex: 0x63C8BE),
            qrTint: Color(hex: 0xB08CFF),
            trayShadowOpacity: 0.42,
            trayShadowRadius: 30,
            cardShadowSelectedOpacity: 0.22,
            cardShadowNormalOpacity: 0.10,
            elevatedShadowOpacity: 0.32,
            nsBgBase: NSColor(srgbRed: 0x0B / 255, green: 0x0E / 255, blue: 0x14 / 255, alpha: 1)
        ),
        recipe: softRecipe
    )

    static let paper = ThemeDefinition(
        id: .paper,
        nameZh: "晨雾微光",
        nameEn: "Morning Paper",
        appearance: .light,
        palette: ThemePalette(
            bgBase: Color(hex: 0xF2F4F8),
            bgElevated: Color(hex: 0xFFFFFF),
            bgHighlight: Color(hex: 0xE9EDF4),
            bgHover: Color(hex: 0xDDE4EE),
            bgSidebar: Color(hex: 0xECEFF5),
            textPrimary: Color(hex: 0x1B2430),
            textSecondary: Color(hex: 0x3A4656),
            textMuted: Color(hex: 0x6F7D90),
            textDim: Color(hex: 0x9BA6B4),
            border: Color(hex: 0xC9D2DE),
            borderSubtle: Color.black.opacity(0.07),
            accent: Color(hex: 0x586FD6),
            accentSecondary: Color(hex: 0x2B858A),
            accentForeground: Color.white,
            danger: Color(hex: 0xC94B67),
            success: Color(hex: 0x27865E),
            warning: Color(hex: 0xA56B00),
            kindText: Color(hex: 0x386FC5),
            kindLink: Color(hex: 0x7556B8),
            kindImage: Color(hex: 0x267F78),
            qrTint: Color(hex: 0x7659B5),
            trayShadowOpacity: 0.13,
            trayShadowRadius: 24,
            cardShadowSelectedOpacity: 0.11,
            cardShadowNormalOpacity: 0.045,
            elevatedShadowOpacity: 0.11,
            nsBgBase: NSColor(srgbRed: 0xF2 / 255, green: 0xF4 / 255, blue: 0xF8 / 255, alpha: 1)
        ),
        recipe: softRecipe
    )

    static let sakura = ThemeDefinition(
        id: .sakura,
        nameZh: "绯樱和纸",
        nameEn: "Sakura Paper",
        appearance: .light,
        palette: ThemePalette(
            bgBase: Color(hex: 0xFFF7FA),
            bgElevated: Color(hex: 0xFFFFFF),
            bgHighlight: Color(hex: 0xFFEBF2),
            bgHover: Color(hex: 0xFFE0EC),
            bgSidebar: Color(hex: 0xFFF2F7),
            textPrimary: Color(hex: 0x2E2429),
            textSecondary: Color(hex: 0x5C4D55),
            textMuted: Color(hex: 0x877680),
            textDim: Color(hex: 0xB3A2AC),
            border: Color(hex: 0xFAD3E1),
            borderSubtle: Color(hex: 0xEE5E8F, opacity: 0.12),
            accent: Color(hex: 0xEE5E8F),
            accentSecondary: Color(hex: 0xE66E85),
            accentForeground: Color.white,
            danger: Color(hex: 0xDF465B),
            success: Color(hex: 0x2FA075),
            warning: Color(hex: 0xC47E19),
            kindText: Color(hex: 0x4B84CE),
            kindLink: Color(hex: 0x8D6CD8),
            kindImage: Color(hex: 0x2F9E8F),
            qrTint: Color(hex: 0xE35D8D),
            trayShadowOpacity: 0.09,
            trayShadowRadius: 24,
            cardShadowSelectedOpacity: 0.09,
            cardShadowNormalOpacity: 0.035,
            elevatedShadowOpacity: 0.08,
            nsBgBase: NSColor(srgbRed: 0xFF / 255, green: 0xF7 / 255, blue: 0xFA / 255, alpha: 1)
        ),
        recipe: ThemeRecipe(
            shape: .rounded,
            border: .single,
            buttonChrome: .soft,
            backdrop: .sakuraWash,
            typography: .rounded,
            motion: .fluid,
            metrics: ThemeMetrics(
                panelCorner: 18,
                cardCorner: 12,
                controlCorner: 9,
                toolbarIconSize: 30
            ),
            clothesline: .sakura
        )
    )

    static let blueprint = ThemeDefinition(
        id: .blueprint,
        nameZh: "赛博朋克",
        nameEn: "Cyberpunk",
        appearance: .dark,
        palette: ThemePalette(
            bgBase: Color(hex: 0x08090B),
            bgElevated: Color(hex: 0x12161C),
            bgHighlight: Color(hex: 0x1B222B),
            bgHover: Color(hex: 0x252E38),
            bgSidebar: Color(hex: 0x0D1014),
            textPrimary: Color(hex: 0xEAFBFF),
            textSecondary: Color(hex: 0xC3D4D9),
            textMuted: Color(hex: 0x82949B),
            textDim: Color(hex: 0x536168),
            border: Color(hex: 0x168D99),
            borderSubtle: Color(hex: 0x00F0FF).opacity(0.24),
            accent: Color(hex: 0xFCEE0A),
            accentSecondary: Color(hex: 0x00F0FF),
            accentForeground: Color(hex: 0x08090B),
            danger: Color(hex: 0xFF2A4F),
            success: Color(hex: 0x34F5A4),
            warning: Color(hex: 0xFCEE0A),
            kindText: Color(hex: 0x00F0FF),
            kindLink: Color(hex: 0xB892FF),
            kindImage: Color(hex: 0x34F5A4),
            qrTint: Color(hex: 0xFF2A4F),
            trayShadowOpacity: 0.46,
            trayShadowRadius: 24,
            cardShadowSelectedOpacity: 0.24,
            cardShadowNormalOpacity: 0.11,
            elevatedShadowOpacity: 0.34,
            nsBgBase: NSColor(srgbRed: 0x08 / 255, green: 0x09 / 255, blue: 0x0B / 255, alpha: 1)
        ),
        recipe: ThemeRecipe(
            shape: .chamfered,
            border: .signalCorners,
            buttonChrome: .technical,
            backdrop: .draftingGrid,
            typography: .technical,
            motion: .precise,
            metrics: ThemeMetrics(
                panelCorner: 16,
                cardCorner: 10,
                controlCorner: 7,
                toolbarIconSize: 30
            )
        )
    )

    static let glass = ThemeDefinition(
        id: .glass,
        nameZh: "流光玻璃",
        nameEn: "Liquid Glass",
        appearance: .light,
        palette: ThemePalette(
            bgBase: Color(hex: 0xEAF3FD),
            bgElevated: Color.white.opacity(0.58),
            bgHighlight: Color.white.opacity(0.42),
            bgHover: Color.white.opacity(0.68),
            bgSidebar: Color(hex: 0xEDF6FF, opacity: 0.62),
            textPrimary: Color(hex: 0x102033),
            textSecondary: Color(hex: 0x34475D),
            textMuted: Color(hex: 0x64778D),
            textDim: Color(hex: 0x8A9AAF),
            border: Color.white.opacity(0.82),
            borderSubtle: Color.white.opacity(0.62),
            accent: Color(hex: 0x0A84FF),
            accentSecondary: Color(hex: 0x6E5CF6),
            accentForeground: Color.white,
            danger: Color(hex: 0xD92D55),
            success: Color(hex: 0x16845B),
            warning: Color(hex: 0xA96700),
            kindText: Color(hex: 0x0A72D8),
            kindLink: Color(hex: 0x6750C9),
            kindImage: Color(hex: 0x148072),
            qrTint: Color(hex: 0x735ACB),
            trayShadowOpacity: 0.15,
            trayShadowRadius: 26,
            cardShadowSelectedOpacity: 0.13,
            cardShadowNormalOpacity: 0.055,
            elevatedShadowOpacity: 0.13,
            nsBgBase: NSColor(srgbRed: 0xEA / 255, green: 0xF3 / 255, blue: 0xFD / 255, alpha: 1)
        ),
        recipe: ThemeRecipe(
            shape: .rounded,
            border: .specular,
            buttonChrome: .glass,
            backdrop: .liquidGlass,
            typography: .system,
            motion: .fluid,
            metrics: ThemeMetrics(
                panelCorner: 22,
                cardCorner: 16,
                controlCorner: 12,
                toolbarIconSize: 30
            )
        ),
        supportsTranslucency: true
    )

    static let pixel = ThemeDefinition(
        id: .pixel,
        nameZh: "像素背包",
        nameEn: "Pixel Pack",
        appearance: .dark,
        palette: ThemePalette(
            bgBase: Color(hex: 0x17182B),
            bgElevated: Color(hex: 0x262A43),
            bgHighlight: Color(hex: 0x343B5A),
            bgHover: Color(hex: 0x465273),
            bgSidebar: Color(hex: 0x111322),
            textPrimary: Color(hex: 0xFFF3C4),
            textSecondary: Color(hex: 0xCAD1C5),
            textMuted: Color(hex: 0x8B9BB4),
            textDim: Color(hex: 0x596681),
            border: Color(hex: 0x0B0D18),
            borderSubtle: Color(hex: 0x596681),
            accent: Color(hex: 0xFFD35A),
            accentSecondary: Color(hex: 0x55C4D3),
            accentForeground: Color(hex: 0x17182B),
            danger: Color(hex: 0xE05263),
            success: Color(hex: 0x64C260),
            warning: Color(hex: 0xF29B42),
            kindText: Color(hex: 0x55C4D3),
            kindLink: Color(hex: 0xA98AD4),
            kindImage: Color(hex: 0x64C260),
            qrTint: Color(hex: 0xFFD35A),
            trayShadowOpacity: 0.82,
            trayShadowRadius: 0,
            cardShadowSelectedOpacity: 0.92,
            cardShadowNormalOpacity: 0.72,
            elevatedShadowOpacity: 0.78,
            nsBgBase: NSColor(srgbRed: 0x17 / 255, green: 0x18 / 255, blue: 0x2B / 255, alpha: 1)
        ),
        recipe: ThemeRecipe(
            shape: .square,
            border: .pixelBevel,
            buttonChrome: .pixel,
            backdrop: .pixelGrid,
            typography: .pixel,
            motion: .stepped,
            metrics: ThemeMetrics(
                panelCorner: 0,
                cardCorner: 0,
                controlCorner: 0,
                toolbarIconSize: 32
            )
        )
    )

    static let brutalism = ThemeDefinition(
        id: .brutalism,
        nameZh: "粗野主义",
        nameEn: "Brutalism",
        appearance: .dark,
        palette: ThemePalette(
            bgBase: Color(hex: 0x0A0A0A),
            bgElevated: Color(hex: 0x0A0A0A),
            bgHighlight: Color(hex: 0x171717),
            bgHover: Color(hex: 0x242424),
            bgSidebar: Color(hex: 0x0A0A0A),
            textPrimary: Color.white,
            textSecondary: Color.white,
            textMuted: Color.white.opacity(0.72),
            textDim: Color.white.opacity(0.46),
            border: Color.white.opacity(0.42),
            borderSubtle: Color.white.opacity(0.25),
            accent: Color(hex: 0xFFFF00),
            accentSecondary: Color(hex: 0xFF3366),
            accentForeground: Color(hex: 0x0A0A0A),
            danger: Color(hex: 0xFF3366),
            success: Color(hex: 0x00FFFF),
            warning: Color(hex: 0xFFFF00),
            kindText: Color(hex: 0x00FFFF),
            kindLink: Color(hex: 0xFF3366),
            kindImage: Color(hex: 0xFFFF00),
            qrTint: Color(hex: 0x00FFFF),
            trayShadowOpacity: 0,
            trayShadowRadius: 0,
            cardShadowSelectedOpacity: 0,
            cardShadowNormalOpacity: 0,
            elevatedShadowOpacity: 0,
            nsBgBase: NSColor(srgbRed: 0x0A / 255, green: 0x0A / 255, blue: 0x0A / 255, alpha: 1)
        ),
        recipe: ThemeRecipe(
            shape: .square,
            border: .single,
            buttonChrome: .brutal,
            backdrop: .plain,
            typography: .brutal,
            motion: .brutal,
            metrics: ThemeMetrics(
                panelCorner: 0,
                cardCorner: 0,
                controlCorner: 0,
                toolbarIconSize: 32
            )
        )
    )

    static let all: [ThemeDefinition] = [ink, paper, sakura, blueprint, glass, pixel, brutalism]

    static func definition(for theme: AppTheme) -> ThemeDefinition {
        all.first { $0.id == theme } ?? ink
    }
}

/// Process-wide current theme for token lookups and AppKit bridges.
/// Written only from the main actor via settings load/update; safe for UI token reads.
enum PanelTheme {
    nonisolated(unsafe) private(set) static var theme: AppTheme = .ink
    nonisolated(unsafe) private(set) static var current: ThemeDefinition = ThemeCatalog.ink
    /// 每个半透明主题的表面不透明度，来自设置。
    nonisolated(unsafe) private(set) static var surfaceSolidityByTheme: [AppTheme: Double] = [:]

    /// 当前主题生效的表面不透明度；不支持半透明的主题恒为 0。
    static var surfaceSolidity: Double {
        guard current.supportsTranslucency else { return 0 }
        return ThemeSurfaceOpacity.clamped(surfaceSolidityByTheme[theme] ?? 0)
    }

    @MainActor
    static func apply(_ theme: AppTheme, surfaceSolidity: [AppTheme: Double]? = nil) {
        self.theme = theme
        if let surfaceSolidity { surfaceSolidityByTheme = surfaceSolidity }
        let base = ThemeCatalog.definition(for: theme)
        current = base.applyingSurfaceSolidity(surfaceSolidityByTheme[theme] ?? 0)
    }

    static var nsAppearance: NSAppearance? {
        NSAppearance(named: current.appearance == .dark ? .darkAqua : .aqua)
    }

    static var preferredColorScheme: ColorScheme {
        current.appearance == .dark ? .dark : .light
    }
}

/// Observable façade so SwiftUI trees re-render when the active theme changes.
/// Static `PanelTheme` alone does not invalidate view bodies (lazy rows stay stale until hover).
@MainActor
final class PanelThemeController: ObservableObject {
    static let shared = PanelThemeController()

    @Published private(set) var theme: AppTheme = .ink
    /// Bumps on every apply so dependents always refresh even if appearance is set again.
    @Published private(set) var revision: UInt = 0

    private init() {
        theme = PanelTheme.theme
    }

    /// - Parameter surfaceSolidity: 各主题的表面不透明度；不传时沿用上一次设置的值。
    func apply(_ theme: AppTheme, surfaceSolidity: [AppTheme: Double]? = nil) {
        PanelTheme.apply(theme, surfaceSolidity: surfaceSolidity)
        self.theme = theme
        revision &+= 1
    }

    func notifyLanguageChanged() {
        revision &+= 1
    }

    var nsAppearance: NSAppearance? { PanelTheme.nsAppearance }
    var preferredColorScheme: ColorScheme { PanelTheme.preferredColorScheme }
}

// MARK: - Design tokens

/// PastePlus semantic visual tokens. All feature views should resolve color and motion here.
enum PanelDesign {
    static var recipe: ThemeRecipe { PanelTheme.current.recipe }
    static var isDark: Bool { PanelTheme.current.appearance == .dark }
    static var isPixel: Bool { recipe.buttonChrome == .pixel }
    static var isBrutal: Bool { recipe.buttonChrome == .brutal }
    static var isSakuraClothesline: Bool { recipe.clothesline == .sakura }
    static var usesHardShadow: Bool { isPixel }

    /// 樱枝和纸晾衣架的专用色彩令牌，集中收口于设计系统，避免视图散落硬编码色值。
    enum SakuraClothesline {
        static var rodGradientColors: [Color] {
            [Color(hex: 0xFFF7FA), Color(hex: 0xFFD2E2), Color(hex: 0xF6A9C5)]
        }
        static var rodTopHighlight: Color { Color.white.opacity(0.95) }
        static var rodBottomCrease: Color { Color(hex: 0xDF82A5, opacity: 0.28) }
        static var rodShadow: Color { Color(hex: 0xE26A97, opacity: 0.14) }

        static var finialPetalFill: Color { Color(hex: 0xFFD7E6) }
        static var finialPetalStroke: Color { Color(hex: 0xF59BB9) }
        static var finialCenter: Color { Color(hex: 0xEE5E8F) }
        static var finialCore: Color { Color.white }
        static var finialShadow: Color { Color(hex: 0xE26A97, opacity: 0.20) }

        static var gapPetalLight: Color { Color(hex: 0xFFC9DC) }
        static var gapPetalDeep: Color { Color(hex: 0xFFA8C7) }

        static var pegIdleColors: [Color] { [Color(hex: 0xFFE5EE), Color(hex: 0xFFC2D7)] }
        static var pegIdleRing: Color { Color(hex: 0xCC6B8E) }
        static var pegIdleCleft: Color { Color(hex: 0xB85C7E, opacity: 0.22) }
        static var pegIdleBorder: Color { Color(hex: 0xE38EAB, opacity: 0.36) }
        static var pegIdleShadow: Color { Color(hex: 0xD96A94, opacity: 0.18) }

        static var pegSelectedColors: [Color] { [Color(hex: 0xF574A1), Color(hex: 0xE65285)] }
        static var pegSelectedRing: Color { Color(hex: 0xFFF5F8) }
        static var pegSelectedCore: Color { Color.white }
        static var pegSelectedCleft: Color { Color(hex: 0x9C2853, opacity: 0.30) }
        static var pegSelectedBorder: Color { Color(hex: 0xC93E70, opacity: 0.38) }
        static var pegSelectedShadow: Color { Color(hex: 0xEE5E8F, opacity: 0.30) }

        static var cardBorder: Color { Color(hex: 0xFAD1E0) }
        static var cardSelectedHalo: Color { Color(hex: 0xEE5E8F, opacity: 0.16) }
        static var cardWatermark: Color { PanelDesign.accent.opacity(0.09) }
        static func cardShadow(isRaised: Bool) -> Color {
            isRaised
                ? Color(hex: 0xE05A8A, opacity: 0.18)
                : Color(hex: 0xC9678E, opacity: 0.13)
        }

        static var toolbarGradientColors: [Color] { [Color(hex: 0xFFFFFF), Color(hex: 0xFFF5F9)] }
        static var toolbarBorder: Color { Color(hex: 0xFAD1E0) }
        static var toolbarShadow: Color { Color(hex: 0xD96A94, opacity: 0.14) }
        static var toolbarBlossomPetal: Color { Color(hex: 0xFFBDD4) }
    }

    // MARK: - Backgrounds (theme-dependent)

    static var bgBase: Color { PanelTheme.current.palette.bgBase }
    static var bgElevated: Color { PanelTheme.current.palette.bgElevated }
    static var bgHighlight: Color { PanelTheme.current.palette.bgHighlight }
    static var bgHover: Color { PanelTheme.current.palette.bgHover }
    static var bgSidebar: Color { PanelTheme.current.palette.bgSidebar }

    // MARK: - Text (theme-dependent)

    static var textPrimary: Color { PanelTheme.current.palette.textPrimary }
    static var textSecondary: Color { PanelTheme.current.palette.textSecondary }
    static var textMuted: Color { PanelTheme.current.palette.textMuted }
    static var textDim: Color { PanelTheme.current.palette.textDim }

    // MARK: - Accents & semantic

    static var accent: Color { PanelTheme.current.palette.accent }
    static var accentSecondary: Color { PanelTheme.current.palette.accentSecondary }
    static var accentForeground: Color { PanelTheme.current.palette.accentForeground }
    static var danger: Color { PanelTheme.current.palette.danger }
    static var success: Color { PanelTheme.current.palette.success }
    static var warning: Color { PanelTheme.current.palette.warning }
    static var kindText: Color { PanelTheme.current.palette.kindText }
    static var kindLink: Color { PanelTheme.current.palette.kindLink }
    static var kindImage: Color { PanelTheme.current.palette.kindImage }
    static var qrTint: Color { PanelTheme.current.palette.qrTint }

    // MARK: - Borders & fills

    static var border: Color { PanelTheme.current.palette.border }
    static var borderSubtle: Color { PanelTheme.current.palette.borderSubtle }
    static var hairline: Color { border }
    static var accentSoft: Color { usesHardShadow ? bgHighlight : accent.opacity(0.14) }
    static var pressedFill: Color { usesHardShadow ? bgHover : accent.opacity(0.20) }
    static var selectedFill: Color { accentSoft }
    static var technicalAccentGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: accent, location: 0),
                .init(color: accent, location: 0.80),
                .init(color: accentSecondary, location: 0.81),
                .init(color: accentSecondary, location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
    static var pixelAccentGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: accent, location: 0),
                .init(color: accent, location: 0.58),
                .init(color: warning, location: 0.59),
                .init(color: warning, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
    static var selectionAccentStyle: AnyShapeStyle {
        if isBrutal {
            return AnyShapeStyle(accent)
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [accent, accentSecondary],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // MARK: - Compatibility aliases (existing call sites)

    static var primary: Color { accent }
    static var secondary: Color { accentSecondary }
    static var ink: Color { textPrimary }
    static var mutedInk: Color { textMuted }
    static var trayFill: Color { bgBase }
    static var trayChrome: Color { bgHighlight }
    static var cardFill: Color { bgElevated }
    static var subtleFill: Color { bgHighlight }
    static var fieldFill: Color { bgHighlight }
    static var controlFill: Color { bgHighlight }
    static var inspectorFill: Color { bgElevated }
    static var settingsBackground: Color { bgBase }
    static var settingsSidebar: Color { bgSidebar }
    static var settingsGroup: Color { bgElevated }

    // MARK: - Shadows (theme-dependent)

    static var trayShadow: Color {
        if isPixel {
            return border
        }
        return Color.black.opacity(PanelTheme.current.palette.trayShadowOpacity)
    }
    static var trayShadowRadius: CGFloat { PanelTheme.current.palette.trayShadowRadius }
    static var elevatedShadow: Color {
        if isPixel {
            return border
        }
        return Color.black.opacity(PanelTheme.current.palette.elevatedShadowOpacity)
    }

    static func cardShadow(isSelected: Bool) -> Color {
        if isPixel {
            return border
        }
        return Color.black.opacity(
            isSelected
                ? PanelTheme.current.palette.cardShadowSelectedOpacity
                : PanelTheme.current.palette.cardShadowNormalOpacity
        )
    }

    // MARK: - Geometry

    static var radius: CGFloat { recipe.metrics.controlCorner }
    static var trayRadius: CGFloat { recipe.metrics.panelCorner }
    static var cardRadius: CGFloat { recipe.metrics.cardCorner }
    static var toolbarIconSize: CGFloat { recipe.metrics.toolbarIconSize }
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24
    static var selectionBorderWidth: CGFloat {
        isBrutal || isPixel ? 2 : 1.5
    }
    static var accentBarWidth: CGFloat {
        isBrutal ? 6 : (isPixel ? 4 : 3)
    }

    // MARK: - Motion

    static var pressAnimation: Animation {
        switch recipe.motion {
        case .fluid: .easeOut(duration: 0.10)
        case .precise: .easeOut(duration: 0.08)
        case .stepped: .linear(duration: 0.04)
        case .brutal: .linear(duration: 0.08)
        }
    }

    static var quickAnimation: Animation {
        switch recipe.motion {
        case .fluid: .easeOut(duration: 0.12)
        case .precise: .easeOut(duration: 0.10)
        case .stepped: .linear(duration: 0.06)
        case .brutal: .linear(duration: 0.10)
        }
    }

    static var selectionAnimation: Animation {
        switch recipe.motion {
        case .fluid: .snappy(duration: 0.18, extraBounce: 0.04)
        case .precise: .easeOut(duration: 0.14)
        case .stepped: .linear(duration: 0.08)
        case .brutal: .linear(duration: 0.10)
        }
    }

    static var panelAnimation: Animation {
        switch recipe.motion {
        case .fluid: .smooth(duration: 0.24)
        case .precise: .easeInOut(duration: 0.18)
        case .stepped: .linear(duration: 0.10)
        case .brutal: .linear(duration: 0.14)
        }
    }

    static var themeAnimation: Animation {
        recipe.motion == .stepped || recipe.motion == .brutal
            ? .linear(duration: 0.10)
            : .easeInOut(duration: 0.22)
    }

    // MARK: - Typography

    private static var titleFontDesign: Font.Design {
        switch recipe.typography {
        case .rounded:
            .rounded
        case .technical:
            .monospaced
        case .system:
            .default
        case .pixel:
            .monospaced
        case .brutal:
            .default
        }
    }

    static var pageTitleFont: Font {
        if isBrutal {
            return Font.custom("Impact", size: 24)
        }
        let font = Font.system(
            size: 22,
            weight: recipe.typography == .pixel ? .black : .semibold,
            design: titleFontDesign
        )
        return recipe.typography == .technical ? font.italic() : font
    }

    static var brandFont: Font {
        isBrutal
            ? Font.custom("Impact", size: 16)
            : Font.system(size: 14, weight: .semibold, design: titleFontDesign)
    }

    static var sectionTitleFont: Font {
        if isBrutal {
            return Font.custom("Impact", size: 16)
        }
        return Font.system(
            size: 14,
            weight: recipe.typography == .pixel ? .bold : .semibold,
            design: titleFontDesign
        )
    }

    static var bodyFont: Font {
        if isBrutal {
            return Font.custom("Menlo", size: 13)
        }
        return Font.system(
            size: 13,
            weight: .regular,
            design: recipe.typography == .pixel ? .monospaced : .default
        )
    }
    static var labelFont: Font {
        if isBrutal {
            return Font.custom("Menlo-Bold", size: 12)
        }
        return Font.system(
            size: 12,
            weight: recipe.typography == .pixel ? .bold : .semibold,
            design: recipe.typography == .technical || recipe.typography == .pixel ? .monospaced : .default
        )
    }
    static var captionFont: Font {
        if isBrutal {
            return Font.custom("Menlo", size: 11)
        }
        return Font.system(
            size: 11,
            weight: .medium,
            design: recipe.typography == .pixel ? .monospaced : .default
        )
    }
    static var utilityFont: Font {
        isBrutal
            ? Font.custom("Menlo-Bold", size: 11)
            : Font.system(size: 11, weight: .medium, design: .monospaced)
    }

    // MARK: - AppKit bridges

    static var nsBgBase: NSColor { PanelTheme.current.palette.nsBgBase }
    static var nsAccent: NSColor { NSColor(PanelTheme.current.palette.accent) }
    static var nsCardFill: NSColor { NSColor(PanelTheme.current.palette.bgElevated) }
    static var nsTextPrimary: NSColor { NSColor(PanelTheme.current.palette.textPrimary) }
    static var nsBorder: NSColor { NSColor(PanelTheme.current.palette.border) }
}

// MARK: - Hex color

private extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Theme chrome

enum PanelShapeRole: Equatable {
    case panel
    case card
    case control
    case capsule
}

/// One shape shared by panels, cards and controls. Technical skins use a diagonal cut;
/// pixel skins use the same crisp 90-degree geometry at every component size.
struct PanelChromeShape: InsettableShape {
    private let style: ThemeShapeStyle
    private let role: PanelShapeRole
    private let corner: CGFloat
    private var insetAmount: CGFloat = 0

    init(
        role: PanelShapeRole,
        corner: CGFloat? = nil,
        definition: ThemeDefinition = PanelTheme.current
    ) {
        style = definition.recipe.shape
        self.role = role
        self.corner = corner ?? Self.defaultCorner(for: role, metrics: definition.recipe.metrics)
    }

    func path(in sourceRect: CGRect) -> Path {
        let rect = sourceRect.insetBy(dx: insetAmount, dy: insetAmount)
        guard rect.width > 0, rect.height > 0 else {
            return Path()
        }

        switch style {
        case .rounded:
            let radius = role == .capsule
                ? min(rect.width, rect.height) / 2
                : max(0, corner - insetAmount)
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        case .chamfered:
            let cut = min(
                max(1, corner - insetAmount * 0.35),
                min(rect.width, rect.height) / 2
            )
            var path = Path()
            path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cut))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
            path.closeSubpath()
            return path
        case .square:
            return Rectangle().path(in: rect)
        }
    }

    func inset(by amount: CGFloat) -> PanelChromeShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    private static func defaultCorner(for role: PanelShapeRole, metrics: ThemeMetrics) -> CGFloat {
        switch role {
        case .panel:
            metrics.panelCorner
        case .card:
            metrics.cardCorner
        case .control, .capsule:
            metrics.controlCorner
        }
    }
}

/// Renders the selected theme's border recipe. Technical skins add only short localized
/// hazard/signal marks so compact lists keep a calm, uninterrupted reading rhythm.
struct PanelChromeBorder: View {
    let role: PanelShapeRole
    let color: Color
    let calibrationColor: Color
    let lineWidth: CGFloat
    let corner: CGFloat?
    let definition: ThemeDefinition

    init(
        role: PanelShapeRole,
        color: Color,
        calibrationColor: Color? = nil,
        lineWidth: CGFloat = 1,
        corner: CGFloat? = nil,
        definition: ThemeDefinition = PanelTheme.current
    ) {
        self.role = role
        self.color = color
        self.calibrationColor = calibrationColor ?? color
        self.lineWidth = lineWidth
        self.corner = corner
        self.definition = definition
    }

    var body: some View {
        ZStack {
            PanelChromeShape(role: role, corner: corner, definition: definition)
                .stroke(color, lineWidth: lineWidth)

            if definition.recipe.border == .signalCorners {
                CyberCornerSignals(
                    role: role,
                    hazard: calibrationColor,
                    alert: definition.palette.danger
                )
            }

            if definition.recipe.border == .specular {
                PanelChromeShape(role: role, corner: corner, definition: definition)
                    .inset(by: 0.5)
                    .stroke(
                        LinearGradient(
                            stops: [
                                .init(color: Color.white.opacity(0.95), location: 0),
                                .init(color: Color.white.opacity(0.34), location: 0.38),
                                .init(color: definition.palette.accent.opacity(0.18), location: 0.68),
                                .init(color: definition.palette.accentSecondary.opacity(0.30), location: 1)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: max(1, lineWidth)
                    )
            }

            if definition.recipe.border == .pixelBevel {
                PixelBevelEdges(
                    highlight: definition.palette.borderSubtle,
                    shadow: definition.palette.border
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PixelBevelEdges: View {
    let highlight: Color
    let shadow: Color

    var body: some View {
        Canvas { context, size in
            let thickness: CGFloat = 2

            var lightEdges = Path()
            lightEdges.addRect(CGRect(
                x: 0,
                y: 0,
                width: size.width,
                height: thickness
            ))
            lightEdges.addRect(CGRect(
                x: 0,
                y: thickness,
                width: thickness,
                height: max(0, size.height - thickness)
            ))
            context.fill(lightEdges, with: .color(highlight))

            var darkEdges = Path()
            darkEdges.addRect(CGRect(
                x: thickness,
                y: max(0, size.height - thickness),
                width: max(0, size.width - thickness),
                height: thickness
            ))
            darkEdges.addRect(CGRect(
                x: max(0, size.width - thickness),
                y: thickness,
                width: thickness,
                height: max(0, size.height - thickness)
            ))
            context.fill(darkEdges, with: .color(shadow))
        }
    }
}

private struct CyberCornerSignals: View {
    let role: PanelShapeRole
    let hazard: Color
    let alert: Color

    var body: some View {
        Canvas { context, size in
            let available = max(0, size.width - 16)
            let signalLength = min(role == .panel ? 34 : 20, available * 0.28)
            guard signalLength > 2 else {
                return
            }

            var hazardPath = Path()
            hazardPath.move(to: CGPoint(x: 8, y: 1))
            hazardPath.addLine(to: CGPoint(x: 8 + signalLength, y: 1))
            context.stroke(hazardPath, with: .color(hazard.opacity(0.92)), lineWidth: role == .panel ? 2 : 1.4)

            var alertPath = Path()
            alertPath.move(to: CGPoint(x: size.width - 8 - signalLength * 0.58, y: size.height - 1))
            alertPath.addLine(to: CGPoint(x: size.width - 8, y: size.height - 1))
            context.stroke(alertPath, with: .color(alert.opacity(0.88)), lineWidth: role == .panel ? 2 : 1.4)
        }
    }
}

enum PanelBackdropLevel: Equatable {
    case base
    case elevated
    case sidebar
}

/// Static, inexpensive data grid. It is deliberately non-animated so scrolling card
/// content stays crisp and the texture never competes with clipboard previews.
struct PanelBackdrop: View {
    let level: PanelBackdropLevel
    let definition: ThemeDefinition

    init(
        level: PanelBackdropLevel,
        definition: ThemeDefinition = PanelTheme.current
    ) {
        self.level = level
        self.definition = definition
    }

    var body: some View {
        ZStack {
            fillColor
            switch definition.recipe.backdrop {
            case .plain:
                EmptyView()
            case .draftingGrid:
                CyberDataGrid(
                    gridColor: definition.palette.accentSecondary,
                    signalColor: definition.palette.accent,
                    opacity: gridOpacity
                )
            case .liquidGlass:
                LiquidGlassBackdrop(level: level, definition: definition)
            case .pixelGrid:
                PixelTileGrid(
                    gridColor: definition.palette.borderSubtle,
                    markerColor: definition.palette.accentSecondary,
                    opacity: pixelGridOpacity
                )
            case .sakuraWash:
                SakuraWashBackdrop(level: level)
            }
        }
        .allowsHitTesting(false)
    }

    private var fillColor: Color {
        switch level {
        case .base:
            definition.palette.bgBase
        case .elevated:
            definition.palette.bgElevated
        case .sidebar:
            definition.palette.bgSidebar
        }
    }

    private var gridOpacity: Double {
        switch level {
        case .base: 0.09
        case .elevated: 0.045
        case .sidebar: 0.055
        }
    }

    private var pixelGridOpacity: Double {
        switch level {
        case .base: 0.34
        case .elevated: 0.16
        case .sidebar: 0.24
        }
    }
}

private struct SakuraWashBackdrop: View {
    let level: PanelBackdropLevel

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency || level != .base {
            EmptyView()
        } else {
            GeometryReader { proxy in
                let maxSide = max(proxy.size.width, proxy.size.height)
                ZStack {
                    RadialGradient(
                        colors: [
                            Color(hex: 0xFFD2E3, opacity: 0.24),
                            Color(hex: 0xFFD2E3, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.88, y: 0.12),
                        startRadius: 0,
                        endRadius: max(140, maxSide * 0.52)
                    )

                    RadialGradient(
                        colors: [
                            Color(hex: 0xFFE4EE, opacity: 0.22),
                            Color(hex: 0xFFE4EE, opacity: 0)
                        ],
                        center: UnitPoint(x: 0.12, y: 0.88),
                        startRadius: 0,
                        endRadius: max(130, maxSide * 0.48)
                    )
                }
            }
        }
    }
}

private struct LiquidGlassBackdrop: View {
    let level: PanelBackdropLevel
    let definition: ThemeDefinition

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            if reduceTransparency {
                Color.white.opacity(level == .base ? 0.52 : 0.86)
            } else if level == .base {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.34),
                            definition.palette.accent.opacity(0.08),
                            definition.palette.accentSecondary.opacity(0.10),
                            Color.white.opacity(0.28)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    Circle()
                        .fill(definition.palette.accent.opacity(0.18))
                        .frame(
                            width: max(180, proxy.size.width * 0.52),
                            height: max(180, proxy.size.width * 0.52)
                        )
                        .blur(radius: 54)
                        .offset(x: -proxy.size.width * 0.26, y: -proxy.size.height * 0.20)

                    Circle()
                        .fill(definition.palette.accentSecondary.opacity(0.16))
                        .frame(
                            width: max(160, proxy.size.width * 0.44),
                            height: max(160, proxy.size.width * 0.44)
                        )
                        .blur(radius: 58)
                        .offset(x: proxy.size.width * 0.30, y: proxy.size.height * 0.24)
                }
            } else {
                ZStack {
                    // SwiftUI Material punches a behind-window hole in a
                    // non-opaque NSPanel, so clicks miss controls and auto-hide.
                    Rectangle()
                        .fill(Color.white.opacity(level == .elevated ? 0.42 : 0.28))
                    LinearGradient(
                        colors: [
                            Color.white.opacity(level == .elevated ? 0.34 : 0.22),
                            Color.white.opacity(0.05),
                            definition.palette.accent.opacity(0.06)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        }
        .clipped()
    }
}

private struct CyberDataGrid: View {
    let gridColor: Color
    let signalColor: Color
    let opacity: Double

    var body: some View {
        Canvas { context, size in
            var minorLines = Path()
            for x in stride(from: CGFloat.zero, through: size.width, by: 24) {
                minorLines.move(to: CGPoint(x: x, y: 0))
                minorLines.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: CGFloat.zero, through: size.height, by: 24) {
                minorLines.move(to: CGPoint(x: 0, y: y))
                minorLines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(minorLines, with: .color(gridColor.opacity(opacity)), lineWidth: 0.5)

            var majorLines = Path()
            for x in stride(from: CGFloat.zero, through: size.width, by: 96) {
                majorLines.move(to: CGPoint(x: x, y: 0))
                majorLines.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: CGFloat.zero, through: size.height, by: 96) {
                majorLines.move(to: CGPoint(x: 0, y: y))
                majorLines.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(majorLines, with: .color(gridColor.opacity(opacity * 1.8)), lineWidth: 0.8)

            var signalTicks = Path()
            for x in stride(from: CGFloat.zero, through: size.width, by: 96) {
                for y in stride(from: CGFloat.zero, through: size.height, by: 96) {
                    signalTicks.move(to: CGPoint(x: x + 4, y: y + 1))
                    signalTicks.addLine(to: CGPoint(x: x + 14, y: y + 1))
                }
            }
            context.stroke(signalTicks, with: .color(signalColor.opacity(opacity * 2.4)), lineWidth: 1)
        }
    }
}

private struct PixelTileGrid: View {
    let gridColor: Color
    let markerColor: Color
    let opacity: Double

    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 16
            var grid = Path()
            for x in stride(from: CGFloat.zero, through: size.width, by: cell) {
                grid.addRect(CGRect(x: x, y: 0, width: 1, height: size.height))
            }
            for y in stride(from: CGFloat.zero, through: size.height, by: cell) {
                grid.addRect(CGRect(x: 0, y: y, width: size.width, height: 1))
            }
            context.fill(grid, with: .color(gridColor.opacity(opacity)))

            var markers = Path()
            var column = 0
            for x in stride(from: CGFloat.zero, through: size.width, by: cell * 4) {
                var row = 0
                for y in stride(from: CGFloat.zero, through: size.height, by: cell * 4) {
                    if (column + row * 3).isMultiple(of: 2) {
                        markers.addRect(CGRect(x: x + 5, y: y + 5, width: 4, height: 4))
                    }
                    row += 1
                }
                column += 1
            }
            context.fill(markers, with: .color(markerColor.opacity(min(1, opacity * 1.8))))
        }
    }
}

enum PanelGlassLayer: Equatable {
    case content
    case control
}

/// Adds material only where it serves interaction hierarchy. Content cards receive a
/// lighter treatment than controls so text and previews remain the visual focus.
struct PanelSurfaceFill: View {
    let role: PanelShapeRole
    let color: Color
    let glassLayer: PanelGlassLayer
    let corner: CGFloat?

    @ObservedObject private var themeController = PanelThemeController.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        role: PanelShapeRole,
        color: Color,
        glassLayer: PanelGlassLayer,
        corner: CGFloat? = nil
    ) {
        self.role = role
        self.color = color
        self.glassLayer = glassLayer
        self.corner = corner
    }

    var body: some View {
        let _ = themeController.revision
        ZStack {
            PanelChromeShape(role: role, corner: corner)
                .fill(color)

            if PanelDesign.recipe.buttonChrome == .glass {
                PanelChromeShape(role: role, corner: corner)
                    .fill(
                        Color.white.opacity(
                            reduceTransparency
                                ? (glassLayer == .control ? 0.78 : 0.52)
                                : (glassLayer == .control ? 0.50 : 0.22)
                        )
                    )
                if !reduceTransparency {
                    PanelChromeShape(role: role, corner: corner)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(glassLayer == .control ? 0.42 : 0.24),
                                    Color.white.opacity(0.04),
                                    PanelDesign.accentSecondary.opacity(0.08)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            }
        }
    }
}

// MARK: - Surfaces

struct PremiumPanelBackground: ViewModifier {
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    func body(content: Content) -> some View {
        let _ = themeRevision
        content
            .background(PanelBackdrop(level: .base))
            .clipShape(PanelChromeShape(role: .panel))
            .contentShape(PanelChromeShape(role: .panel))
            .overlay(
                PanelChromeBorder(
                    role: .panel,
                    color: PanelDesign.borderSubtle,
                    calibrationColor: PanelDesign.accent
                )
            )
            .shadow(
                color: PanelDesign.trayShadow,
                radius: PanelDesign.trayShadowRadius,
                x: PanelDesign.usesHardShadow ? 6 : 0,
                y: PanelDesign.usesHardShadow ? 6 : 14
            )
    }
}

struct PremiumSurface: ViewModifier {
    var isSelected = false
    var isAttention = false
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }

    func body(content: Content) -> some View {
        let _ = themeRevision
        content
            .background(
                PanelSurfaceFill(
                    role: .control,
                    color: isSelected ? PanelDesign.selectedFill : PanelDesign.controlFill,
                    glassLayer: .control
                )
            )
            .overlay(
                PanelChromeBorder(
                    role: .control,
                    color: borderColor,
                    calibrationColor: isSelected ? PanelDesign.accentSecondary : borderColor,
                    lineWidth: isSelected ? PanelDesign.selectionBorderWidth : 1
                )
            )
    }

    private var borderColor: Color {
        if isAttention {
            return PanelDesign.danger.opacity(0.70)
        }
        return isSelected ? PanelDesign.accent.opacity(0.90) : PanelDesign.hairline
    }
}

struct PasteCardSurface: ViewModifier {
    var isAttention = false
    var isSelected = false
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let _ = themeRevision
        content
            .background(
                PanelSurfaceFill(
                    role: .card,
                    color: isSelected ? PanelDesign.selectedFill : PanelDesign.cardFill,
                    glassLayer: .content
                )
            )
            .clipShape(PanelChromeShape(role: .card))
            .overlay(
                PanelChromeBorder(
                    role: .card,
                    color: borderColor,
                    calibrationColor: isSelected ? PanelDesign.accentSecondary : borderColor,
                    lineWidth: isSelected || isAttention ? PanelDesign.selectionBorderWidth : 1
                )
            )
            .shadow(
                color: PanelDesign.cardShadow(isSelected: isSelected),
                radius: PanelDesign.usesHardShadow ? 0 : (isSelected ? 9 : 5),
                x: PanelDesign.usesHardShadow ? 3 : 0,
                y: 3
            )
            .animation(reduceMotion ? nil : PanelDesign.selectionAnimation, value: isSelected)
    }

    private var borderColor: Color {
        if isAttention {
            return PanelDesign.danger.opacity(0.75)
        }
        if isSelected {
            return PanelDesign.accent
        }
        return PanelDesign.hairline
    }
}

struct CapsuleActionButtonStyle: ButtonStyle {
    var isProminent = false

    func makeBody(configuration: Configuration) -> some View {
        CapsuleActionButtonBody(configuration: configuration, isProminent: isProminent)
    }
}

/// 胶囊按钮的外观。放在单独的视图里，才能订阅主题变化：
/// `ButtonStyle` 自身的结果会被缓存，切换主题后边框和底色要等悬停才更新。
private struct CapsuleActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let isProminent: Bool

    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject private var themeController = PanelThemeController.shared

    var body: some View {
        let _ = themeController.revision
        configuration.label
            .font(PanelDesign.labelFont)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isProminent ? PanelDesign.accentForeground : PanelDesign.textPrimary)
            .background(
                ZStack {
                    PanelSurfaceFill(
                        role: .control,
                        color: isProminent ? PanelDesign.accent : PanelDesign.bgHighlight,
                        glassLayer: .control
                    )
                    if isProminent, PanelDesign.recipe.buttonChrome == .technical {
                        PanelChromeShape(role: .control)
                            .fill(PanelDesign.technicalAccentGradient)
                    }
                    if isProminent, PanelDesign.isPixel {
                        PanelChromeShape(role: .control)
                            .fill(PanelDesign.pixelAccentGradient)
                    }
                }
            )
            .overlay(
                PanelChromeBorder(
                    role: .control,
                    color: PanelDesign.isBrutal
                        ? PanelDesign.textPrimary
                        : (isProminent ? PanelDesign.accent.opacity(0.72) : PanelDesign.hairline),
                    calibrationColor: isProminent ? PanelDesign.accentForeground : PanelDesign.accent
                )
            )
            .opacity(
                !isEnabled
                    ? 0.42
                    : (PanelDesign.usesHardShadow ? 1 : (configuration.isPressed ? 0.82 : 1))
            )
            .modifier(
                ThemeButtonInteraction(
                    isPressed: configuration.isPressed,
                    isEnabled: isEnabled,
                    pressedScale: 0.975
                )
            )
    }
}

private struct ThemeButtonInteraction: ViewModifier {
    let isPressed: Bool
    let isEnabled: Bool
    let pressedScale: CGFloat

    @ObservedObject private var themeController = PanelThemeController.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let _ = themeController.revision
        return content
            .scaleEffect(scale)
            .offset(x: offset.width, y: offset.height)
            .shadow(
                color: shadowColor,
                radius: 0,
                x: shadowOffset.width,
                y: shadowOffset.height
            )
            .animation(reduceMotion ? nil : PanelDesign.pressAnimation, value: isPressed)
    }

    private var scale: CGFloat {
        PanelDesign.usesHardShadow ? 1 : (isPressed ? pressedScale : 1)
    }

    private var offset: CGSize {
        if PanelDesign.isPixel, isPressed {
            return CGSize(width: 0, height: 2)
        }
        return .zero
    }

    private var shadowColor: Color {
        if PanelDesign.isPixel, isEnabled, !isPressed {
            return PanelDesign.border
        }
        return .clear
    }

    private var shadowOffset: CGSize {
        if PanelDesign.isPixel, !isPressed {
            return CGSize(width: 2, height: 2)
        }
        return .zero
    }
}

struct IconOnlyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconOnlyButtonBody(configuration: configuration)
    }
}

private struct IconOnlyButtonBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    /// 直接订阅主题控制器：只靠环境值时，按钮样式等被 SwiftUI 缓存的部分
    /// 切换主题后不会重画，要等悬停之类的内部状态变化才更新。
    @ObservedObject private var themeController = PanelThemeController.shared
    private var themeRevision: UInt { themeController.revision }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let _ = themeRevision
        configuration.label
            .frame(width: PanelDesign.toolbarIconSize, height: PanelDesign.toolbarIconSize)
            .background(
                PanelSurfaceFill(
                    role: .control,
                    color: configuration.isPressed
                        ? PanelDesign.pressedFill
                        : (isHovering ? PanelDesign.bgHover : PanelDesign.bgHighlight),
                    glassLayer: .control
                )
            )
            .overlay(
                PanelChromeBorder(
                    role: .control,
                    color: isHovering ? PanelDesign.accent.opacity(0.48) : PanelDesign.hairline,
                    calibrationColor: PanelDesign.accentSecondary
                )
            )
            .opacity(isEnabled ? 1 : 0.42)
            .modifier(
                ThemeButtonInteraction(
                    isPressed: configuration.isPressed,
                    isEnabled: isEnabled,
                    pressedScale: 0.92
                )
            )
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isHovering)
            .onHover { isHovering = $0 }
    }
}

private struct PanelHoverSurface: ViewModifier {
    var cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var themeController = PanelThemeController.shared
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let _ = themeController.revision
        return content
            .background(
                PanelChromeShape(role: .control, corner: cornerRadius)
                    .fill(isHovering ? PanelDesign.bgHighlight : Color.clear)
            )
            .overlay(
                PanelChromeBorder(
                    role: .control,
                    color: isHovering ? PanelDesign.accent.opacity(0.28) : Color.clear,
                    calibrationColor: PanelDesign.accentSecondary,
                    corner: cornerRadius
                )
            )
            .animation(reduceMotion ? nil : PanelDesign.quickAnimation, value: isHovering)
            .onHover { isHovering = $0 }
    }
}

extension View {
    func premiumPanelBackground() -> some View {
        modifier(PremiumPanelBackground())
    }

    func premiumSurface(isSelected: Bool = false, isAttention: Bool = false) -> some View {
        modifier(PremiumSurface(isSelected: isSelected, isAttention: isAttention))
    }

    func pasteCardSurface(isAttention: Bool = false, isSelected: Bool = false) -> some View {
        modifier(PasteCardSurface(isAttention: isAttention, isSelected: isSelected))
    }

    func panelHoverSurface(cornerRadius: CGFloat = PanelDesign.radius) -> some View {
        modifier(PanelHoverSurface(cornerRadius: cornerRadius))
    }

    /// Observe theme controller + apply preferred color scheme so panels repaint on switch.
    func appColorScheme() -> some View {
        modifier(AppColorSchemeModifier())
    }

    /// Backward-compatible alias.
    func grokNightScheme() -> some View {
        appColorScheme()
    }
}

private struct AppColorSchemeModifier: ViewModifier {
    @ObservedObject private var theme = PanelThemeController.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(theme.preferredColorScheme)
            .tint(PanelDesign.accent)
            // Propagate revision so lazy rows / nested views re-resolve PanelDesign tokens.
            .environment(\.panelThemeRevision, theme.revision)
            .environment(\.panelTheme, theme.theme)
            .animation(reduceMotion ? nil : PanelDesign.themeAnimation, value: theme.theme)
    }
}

private struct PanelThemeRevisionKey: EnvironmentKey {
    static let defaultValue: UInt = 0
}

private struct PanelThemeKey: EnvironmentKey {
    static let defaultValue: AppTheme = .ink
}

private struct PanelCompactToolbarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var panelThemeRevision: UInt {
        get { self[PanelThemeRevisionKey.self] }
        set { self[PanelThemeRevisionKey.self] = newValue }
    }

    var panelTheme: AppTheme {
        get { self[PanelThemeKey.self] }
        set { self[PanelThemeKey.self] = newValue }
    }

    /// 紧凑工具栏：按钮、搜索框和筛选项整体缩小一档，用于标准卡片栏的顶栏。
    var panelCompactToolbar: Bool {
        get { self[PanelCompactToolbarKey.self] }
        set { self[PanelCompactToolbarKey.self] = newValue }
    }
}
