using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using PastePlus.Core.Settings;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace PastePlus.App.Views;

/// <summary>
/// 界面配色，与 mac 版 PanelDesign 的 ThemeCatalog 6 套主题（ink / paper / blueprint / glass / pixel / brutalism）一一对应。
/// 界面全部用代码构建，主题切换时各窗口按新的 Palette 重建可见部分。
/// </summary>
internal sealed record Palette
{
    public static Color AnnotationColor(uint rgb) => Hex(rgb);

    public static Color GroupColor(int index) =>
        Hex(Core.Models.ClipboardGroupPalette.ColorRgb[Core.Models.ClipboardGroupPalette.Normalize(index)]);

    public required AppTheme ThemeId { get; init; }
    public required string Code { get; init; }
    public required string NameZh { get; init; }
    public required string NameEn { get; init; }
    public string DisplayName => L(NameZh, NameEn);

    public required bool IsDark { get; init; }
    public required Color BgBase { get; init; }
    public required Color BgElevated { get; init; }
    public required Color BgHighlight { get; init; }
    public required Color BgHover { get; init; }
    public required Color BgSidebar { get; init; }
    public required Color TextPrimary { get; init; }
    public required Color TextSecondary { get; init; }
    public required Color TextMuted { get; init; }
    public required Color TextDim { get; init; }
    public required Color Border { get; init; }
    public required Color BorderSubtle { get; init; }
    public required Color Accent { get; init; }
    public required Color AccentSecondary { get; init; }
    public required Color AccentForeground { get; init; }
    public required Color Danger { get; init; }
    public required Color Success { get; init; }
    public required Color Warning { get; init; }
    public required Color KindText { get; init; }
    public required Color KindLink { get; init; }
    public required Color KindImage { get; init; }
    public required Color QrTint { get; init; }

    public double CardCorner { get; init; } = 12;
    public double HangingCardCorner { get; init; } = 10;
    public double ControlCorner { get; init; } = 9;
    public double PillCorner { get; init; } = 14;
    public double PanelCorner { get; init; } = 18;
    public double SelectionBorderWidth { get; init; } = 1.5;
    public double AccentBarWidth { get; init; } = 3;
    public double ElevatedShadowOpacity { get; init; } = 0.32;
    public bool SupportsTranslucency { get; init; }
    public bool UsesWindowAcrylic { get; init; }
    public bool UsesHardShadow { get; init; }
    public bool UsesMonospaceLabels { get; init; }
    public bool UsesFlatSelectionAccent { get; init; }
    public Color ShadowColor { get; init; } = Color.FromArgb(0xFF, 0, 0, 0);
    public double SurfaceSolidity { get; init; }

    public static readonly Palette Ink = new()
    {
        ThemeId = AppTheme.Ink,
        Code = "ink",
        NameZh = "暗夜墨色",
        NameEn = "Midnight Ink",
        IsDark = true,
        BgBase = Hex(0x0B0E14),
        BgElevated = Hex(0x121722),
        BgHighlight = Hex(0x1A2230),
        BgHover = Hex(0x253044),
        BgSidebar = Hex(0x0F131C),
        TextPrimary = Hex(0xEEF2F8),
        TextSecondary = Hex(0xC7D0DF),
        TextMuted = Hex(0x8390A3),
        TextDim = Hex(0x5F6B7C),
        Border = Hex(0x2D394D),
        BorderSubtle = Color.FromArgb(19, 255, 255, 255), // 白 @0.075
        Accent = Hex(0xBB9AF7),
        AccentSecondary = Hex(0x7AA2F7),
        AccentForeground = Hex(0x101624),
        Danger = Hex(0xFF7A90),
        Success = Hex(0x73D5A2),
        Warning = Hex(0xF5C76A),
        KindText = Hex(0x78A9FF),
        KindLink = Hex(0xA995FF),
        KindImage = Hex(0x63C8BE),
        QrTint = Hex(0xB08CFF),
        CardCorner = 12,
        HangingCardCorner = 10,
        ControlCorner = 9,
        PillCorner = 14,
        PanelCorner = 18,
        SelectionBorderWidth = 1.5,
        AccentBarWidth = 3,
        ElevatedShadowOpacity = 0.32,
        UsesHardShadow = false,
        ShadowColor = Color.FromArgb(0xFF, 0, 0, 0),
    };

    public static readonly Palette Paper = new()
    {
        ThemeId = AppTheme.Paper,
        Code = "paper",
        NameZh = "晨雾微光",
        NameEn = "Morning Paper",
        IsDark = false,
        BgBase = Hex(0xF2F4F8),
        BgElevated = Hex(0xFFFFFF),
        BgHighlight = Hex(0xE9EDF4),
        BgHover = Hex(0xDDE4EE),
        BgSidebar = Hex(0xECEFF5),
        TextPrimary = Hex(0x1B2430),
        TextSecondary = Hex(0x3A4656),
        TextMuted = Hex(0x6F7D90),
        TextDim = Hex(0x9BA6B4),
        Border = Hex(0xC9D2DE),
        BorderSubtle = Color.FromArgb(18, 0, 0, 0), // 黑 @0.07
        Accent = Hex(0x586FD6),
        AccentSecondary = Hex(0x2B858A),
        AccentForeground = Hex(0xFFFFFF),
        Danger = Hex(0xC94B67),
        Success = Hex(0x27865E),
        Warning = Hex(0xA56B00),
        KindText = Hex(0x386FC5),
        KindLink = Hex(0x7556B8),
        KindImage = Hex(0x267F78),
        QrTint = Hex(0x7659B5),
        CardCorner = 12,
        HangingCardCorner = 10,
        ControlCorner = 9,
        PillCorner = 14,
        PanelCorner = 18,
        SelectionBorderWidth = 1.5,
        AccentBarWidth = 3,
        ElevatedShadowOpacity = 0.11,
        UsesHardShadow = false,
        ShadowColor = Color.FromArgb(0xFF, 0, 0, 0),
    };

    public static readonly Palette Blueprint = new()
    {
        ThemeId = AppTheme.Blueprint,
        Code = "blueprint",
        NameZh = "赛博朋克",
        NameEn = "Cyberpunk",
        IsDark = true,
        BgBase = Hex(0x08090B),
        BgElevated = Hex(0x12161C),
        BgHighlight = Hex(0x1B222B),
        BgHover = Hex(0x252E38),
        BgSidebar = Hex(0x0D1014),
        TextPrimary = Hex(0xEAFBFF),
        TextSecondary = Hex(0xC3D4D9),
        TextMuted = Hex(0x82949B),
        TextDim = Hex(0x536168),
        Border = Hex(0x168D99),
        BorderSubtle = Color.FromArgb(61, 0x00, 0xF0, 0xFF), // 0x00F0FF @0.24
        Accent = Hex(0xFCEE0A),
        AccentSecondary = Hex(0x00F0FF),
        AccentForeground = Hex(0x08090B),
        Danger = Hex(0xFF2A4F),
        Success = Hex(0x34F5A4),
        Warning = Hex(0xFCEE0A),
        KindText = Hex(0x00F0FF),
        KindLink = Hex(0xB892FF),
        KindImage = Hex(0x34F5A4),
        QrTint = Hex(0xFF2A4F),
        CardCorner = 8,
        HangingCardCorner = 6,
        ControlCorner = 6,
        PillCorner = 6,
        PanelCorner = 14,
        SelectionBorderWidth = 1.5,
        AccentBarWidth = 3,
        ElevatedShadowOpacity = 0.34,
        UsesMonospaceLabels = true,
    };

    public static readonly Palette Glass = new()
    {
        ThemeId = AppTheme.Glass,
        Code = "glass",
        NameZh = "流光玻璃",
        NameEn = "Liquid Glass",
        IsDark = false,
        SupportsTranslucency = true,
        UsesWindowAcrylic = true,
        BgBase = Hex(0xEAF3FD),
        BgElevated = Color.FromArgb(148, 255, 255, 255), // 白 @0.58
        BgHighlight = Color.FromArgb(107, 255, 255, 255), // 白 @0.42
        BgHover = Color.FromArgb(173, 255, 255, 255), // 白 @0.68
        BgSidebar = Color.FromArgb(158, 0xED, 0xF6, 0xFF), // 0xEDF6FF @0.62
        TextPrimary = Hex(0x102033),
        TextSecondary = Hex(0x34475D),
        TextMuted = Hex(0x64778D),
        TextDim = Hex(0x8A9AAF),
        // 与 mac 差异：mac 在真实毛玻璃上用 white@0.82 描边；WinUI 上部分表面无原生模糊，改用冰蓝描边保证控件边界清晰可读。
        Border = Color.FromArgb(230, 0xC4, 0xD9, 0xF0), // 0xC4D9F0 @0.90
        BorderSubtle = Color.FromArgb(31, 0x10, 0x20, 0x33), // 0x102033 @0.12
        Accent = Hex(0x0A84FF),
        AccentSecondary = Hex(0x6E5CF6),
        AccentForeground = Hex(0xFFFFFF),
        Danger = Hex(0xD92D55),
        Success = Hex(0x16845B),
        Warning = Hex(0xA96700),
        KindText = Hex(0x0A72D8),
        KindLink = Hex(0x6750C9),
        KindImage = Hex(0x148072),
        QrTint = Hex(0x735ACB),
        CardCorner = 16,
        HangingCardCorner = 14,
        ControlCorner = 12,
        PillCorner = 14,
        PanelCorner = 20,
        SelectionBorderWidth = 1.5,
        AccentBarWidth = 3,
        ElevatedShadowOpacity = 0.13,
    };

    public static readonly Palette Pixel = new()
    {
        ThemeId = AppTheme.Pixel,
        Code = "pixel",
        NameZh = "像素背包",
        NameEn = "Pixel Pack",
        IsDark = true,
        UsesHardShadow = true,
        UsesMonospaceLabels = true,
        BgBase = Hex(0x17182B),
        BgElevated = Hex(0x262A43),
        BgHighlight = Hex(0x343B5A),
        BgHover = Hex(0x465273),
        BgSidebar = Hex(0x111322),
        TextPrimary = Hex(0xFFF3C4),
        TextSecondary = Hex(0xCAD1C5),
        TextMuted = Hex(0x8B9BB4),
        TextDim = Hex(0x596681),
        // 与 mac 差异：mac 使用深色外框 + 内斜角双描边；WinUI Border 为单层描边，用 #596681 兼顾轮廓与对比度。
        Border = Hex(0x596681),
        BorderSubtle = Color.FromArgb(140, 0x59, 0x66, 0x81), // 0x596681 @0.55
        Accent = Hex(0xFFD35A),
        AccentSecondary = Hex(0x55C4D3),
        AccentForeground = Hex(0x17182B),
        Danger = Hex(0xE05263),
        Success = Hex(0x64C260),
        Warning = Hex(0xF29B42),
        KindText = Hex(0x55C4D3),
        KindLink = Hex(0xA98AD4),
        KindImage = Hex(0x64C260),
        QrTint = Hex(0xFFD35A),
        CardCorner = 0,
        HangingCardCorner = 0,
        ControlCorner = 0,
        PillCorner = 0,
        PanelCorner = 0,
        SelectionBorderWidth = 2.0,
        AccentBarWidth = 4,
        ElevatedShadowOpacity = 0.78,
        ShadowColor = Hex(0x0B0D18),
    };

    public static readonly Palette Brutalism = new()
    {
        ThemeId = AppTheme.Brutalism,
        Code = "brutalism",
        NameZh = "粗野主义",
        NameEn = "Brutalism",
        IsDark = true,
        UsesMonospaceLabels = true,
        UsesFlatSelectionAccent = true,
        BgBase = Hex(0x0A0A0A),
        BgElevated = Hex(0x0A0A0A),
        BgHighlight = Hex(0x171717),
        BgHover = Hex(0x242424),
        BgSidebar = Hex(0x0A0A0A),
        TextPrimary = Hex(0xFFFFFF),
        TextSecondary = Hex(0xFFFFFF),
        TextMuted = Color.FromArgb(184, 255, 255, 255), // 白 @0.72
        TextDim = Color.FromArgb(117, 255, 255, 255), // 白 @0.46
        Border = Color.FromArgb(107, 255, 255, 255), // 白 @0.42
        BorderSubtle = Color.FromArgb(64, 255, 255, 255), // 白 @0.25
        Accent = Hex(0xFFFF00),
        AccentSecondary = Hex(0xFF3366),
        AccentForeground = Hex(0x0A0A0A),
        Danger = Hex(0xFF3366),
        Success = Hex(0x00FFFF),
        Warning = Hex(0xFFFF00),
        KindText = Hex(0x00FFFF),
        KindLink = Hex(0xFF3366),
        KindImage = Hex(0xFFFF00),
        QrTint = Hex(0x00FFFF),
        CardCorner = 0,
        HangingCardCorner = 0,
        ControlCorner = 0,
        PillCorner = 0,
        PanelCorner = 0,
        SelectionBorderWidth = 2.0,
        AccentBarWidth = 6,
        ElevatedShadowOpacity = 0,
    };

    public static IReadOnlyList<Palette> All { get; } = [Ink, Paper, Blueprint, Glass, Pixel, Brutalism];

    /// <summary>跟随系统时按 Windows 的应用深浅色模式取 ink 或 paper，并按需应用表面不透明度。</summary>
    public static Palette For(AppTheme theme, double surfaceSolidity = 0)
    {
        var resolved = theme switch
        {
            AppTheme.Ink => Ink,
            AppTheme.Paper => Paper,
            AppTheme.Blueprint => Blueprint,
            AppTheme.Glass => Glass,
            AppTheme.Pixel => Pixel,
            AppTheme.Brutalism => Brutalism,
            _ => SystemPrefersDark() ? Ink : Paper,
        };
        return resolved.ApplyingSurfaceSolidity(surfaceSolidity);
    }

    public static Palette For(AppSettings settings) => For(settings.Theme, settings.CurrentSurfaceSolidity);

    /// <summary>把半透明主题的表面色往实色推；不支持半透明或 solidity &lt;= 0 时返回原样。</summary>
    public Palette ApplyingSurfaceSolidity(double solidity)
    {
        var clamped = ThemeSurfaceOpacity.Clamped(solidity);
        if (!SupportsTranslucency || clamped <= 0) return this;
        Color Solidify(Color color)
        {
            if (color.A >= 255) return color;
            var alpha = ThemeSurfaceOpacity.Alpha(color.A / 255.0, clamped);
            return Color.FromArgb((byte)Math.Round(alpha * 255.0), color.R, color.G, color.B);
        }
        return this with
        {
            BgBase = Solidify(BgBase),
            BgElevated = Solidify(BgElevated),
            BgHighlight = Solidify(BgHighlight),
            BgHover = Solidify(BgHover),
            BgSidebar = Solidify(BgSidebar),
            SurfaceSolidity = clamped,
        };
    }

    public ElementTheme ElementTheme => IsDark ? ElementTheme.Dark : ElementTheme.Light;

    /// <summary>选中项的填充：硬阴影（像素）主题用实色 bgHighlight，其余用 accent @0.14。</summary>
    public Color SelectedFill => UsesHardShadow ? BgHighlight : Alpha(Accent, 0.14);

    /// <summary>按下态的填充：硬阴影（像素）主题用实色 bgHover，其余用 accent @0.20。</summary>
    public Color PressedFill => UsesHardShadow ? BgHover : Alpha(Accent, 0.20);

    public Color KindTint(Core.Models.ClipboardKind kind) => kind switch
    {
        Core.Models.ClipboardKind.Link => KindLink,
        Core.Models.ClipboardKind.Image => KindImage,
        _ => KindText,
    };

    /// <summary>把半透明前景色合成到不透明背景色上，供不支持半透明底板的阴影宿主等处使用。</summary>
    public static Color OpaqueComposite(Color foreground, Color background)
    {
        if (foreground.A >= 255) return foreground;
        var a = foreground.A / 255.0;
        var inv = 1.0 - a;
        byte Blend(byte fg, byte bg) => (byte)Math.Clamp(Math.Round(fg * a + bg * inv), 0, 255);
        return Color.FromArgb(0xFF, Blend(foreground.R, background.R), Blend(foreground.G, background.G), Blend(foreground.B, background.B));
    }

    /// <summary>流光玻璃主题的窗口底色渐变：有原生亚克力时半透明叠加，否则回退为不透明冰蓝渐变。</summary>
    public static LinearGradientBrush GlassWindowBackdropBrush(Palette palette, bool hasNativeAcrylic, bool useElevatedRoot = false)
    {
        var alpha = hasNativeAcrylic
            ? (byte)Math.Round(ThemeSurfaceOpacity.Alpha(useElevatedRoot ? 0.68 : 0.60, palette.SurfaceSolidity) * 255.0)
            : (byte)0xFF;
        Color Tint(byte r, byte g, byte b) => Color.FromArgb(alpha, r, g, b);
        return new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0),
            EndPoint = new Windows.Foundation.Point(1, 1),
            GradientStops =
            {
                new GradientStop { Color = Tint(0xEC, 0xF5, 0xFF), Offset = 0 },
                new GradientStop { Color = Tint(0xE6, 0xF0, 0xFD), Offset = 0.55 },
                new GradientStop { Color = Tint(0xEC, 0xEA, 0xFD), Offset = 1 },
            },
        };
    }

    /// <summary>卡片表面画刷：流光玻璃未选中时带轻微磨砂高光，其余主题返回纯色画刷。</summary>
    public static Brush CardSurfaceBrush(Palette palette, bool selected)
    {
        if (selected || !palette.SupportsTranslucency)
        {
            return Brush(selected ? palette.SelectedFill : palette.BgElevated);
        }
        var topAlpha = (byte)Math.Round(ThemeSurfaceOpacity.Alpha(0.72, palette.SurfaceSolidity) * 255.0);
        return new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0),
            EndPoint = new Windows.Foundation.Point(0, 1),
            GradientStops =
            {
                new GradientStop { Color = Color.FromArgb(topAlpha, 255, 255, 255), Offset = 0 },
                new GradientStop { Color = palette.BgElevated, Offset = 1 },
            },
        };
    }

    /// <summary>卡片描边画刷：流光玻璃常态返回对角高光渐变，选中/悬停及其他主题返回纯色画刷。</summary>
    public static Brush CardBorderBrush(Palette palette, bool selected, bool hover)
    {
        if (selected) return Brush(palette.Accent);
        if (hover) return Brush(palette.Accent, 0.40);
        if (palette.SupportsTranslucency)
        {
            return new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0, 0),
                EndPoint = new Windows.Foundation.Point(1, 1),
                GradientStops =
                {
                    new GradientStop { Color = Color.FromArgb(235, 255, 255, 255), Offset = 0 },
                    new GradientStop { Color = Color.FromArgb(224, 0xC4, 0xD9, 0xF0), Offset = 0.52 },
                    new GradientStop { Color = Alpha(palette.AccentSecondary, 0.28), Offset = 1 },
                },
            };
        }
        return Brush(palette.Border);
    }

    /// <summary>按主题特征把阴影应用到 <see cref="RoundedShadow"/>：粗野主义关闭、像素主题硬偏移、玻璃主题合成不透明底板。</summary>
    public static void ApplyShadow(RoundedShadow shadow, Palette palette, Color fill, double radius, double opacity, double offsetY)
    {
        if (opacity <= 0 || palette.ElevatedShadowOpacity <= 0)
        {
            shadow.Update(fill, radius: 0, opacity: 0, offsetY: 0);
            return;
        }
        if (palette.UsesHardShadow)
        {
            shadow.Update(fill, radius: 0, opacity: opacity, offsetY: 3, shadowColor: palette.ShadowColor, offsetX: 3);
            return;
        }
        var hostFill = palette.SupportsTranslucency ? OpaqueComposite(fill, palette.BgBase) : fill;
        shadow.Update(hostFill, radius, opacity, offsetY, shadowColor: palette.ShadowColor);
    }

    private static readonly UISettings SystemSettings = new();
    [ThreadStatic] private static Dictionary<uint, SolidColorBrush>? _brushes;

    public static SolidColorBrush Brush(Color color)
    {
        var key = ((uint)color.A << 24) | ((uint)color.R << 16) | ((uint)color.G << 8) | color.B;
        var cache = _brushes ??= [];
        if (cache.TryGetValue(key, out var cached)) return cached;
        var brush = new SolidColorBrush(color);
        if (cache.Count < 512) cache[key] = brush;
        return brush;
    }

    public static SolidColorBrush Brush(Color color, double opacity) => Brush(Alpha(color, opacity));

    public static Color Alpha(Color color, double opacity) =>
        Color.FromArgb((byte)Math.Round(color.A * opacity), color.R, color.G, color.B);

    /// <summary>系统“应用模式”为深色时，系统前景色是白色。</summary>
    private static bool SystemPrefersDark()
    {
        var foreground = SystemSettings.GetColorValue(UIColorType.Foreground);
        return foreground.R + foreground.G + foreground.B > 3 * 128;
    }

    private static Color Hex(uint rgb) => Color.FromArgb(0xFF, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
}
