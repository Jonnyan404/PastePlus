namespace PastePlus.Core.Presentation;

/// <summary>
/// 截图标注颜色，与 mac ScreenshotAnnotationColor 一致：色板是 6 个预设色（不含黑白，改由色盘自选），
/// 设置里存字符串——预设色和旧版的白、黑用名字（"red"…），其余写成 "#RRGGBB"。
/// </summary>
public static class AnnotationColors
{
    public const uint Default = 0xFF3B30;

    private static readonly (string Key, string TitleZh, string TitleEn, uint Rgb)[] PresetDefs =
    [
        ("red", "红色", "Red", 0xFF3B30), ("orange", "橙色", "Orange", 0xFF9400), ("yellow", "黄色", "Yellow", 0xFFD60A),
        ("green", "绿色", "Green", 0x33C759), ("blue", "蓝色", "Blue", 0x337AFF), ("purple", "紫色", "Purple", 0xBA66FA),
    ];

    private static readonly (string Key, string TitleZh, string TitleEn, uint Rgb)[] LegacyDefs =
        [("white", "白色", "White", 0xFFFFFF), ("black", "黑色", "Black", 0x14141A)];

    public static (string Key, string Title, uint Rgb)[] Presets =>
        PresetDefs.Select(item => (item.Key, L(item.TitleZh, item.TitleEn), item.Rgb)).ToArray();

    public static bool IsPreset(uint rgb) => PresetDefs.Any(preset => preset.Rgb == (rgb & 0xFFFFFF));

    public static string Title(uint rgb)
    {
        var masked = rgb & 0xFFFFFF;
        foreach (var item in PresetDefs) if (item.Rgb == masked) return L(item.TitleZh, item.TitleEn);
        foreach (var item in LegacyDefs) if (item.Rgb == masked) return L(item.TitleZh, item.TitleEn);
        return Hex(rgb);
    }

    public static string Hex(uint rgb) => $"#{rgb & 0xFFFFFF:X6}";

    public static string Encode(uint rgb) =>
        PresetDefs.Concat(LegacyDefs).FirstOrDefault(item => item.Rgb == (rgb & 0xFFFFFF)).Key ?? Hex(rgb);

    public static uint? Decode(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return null;
        var trimmed = value.Trim();
        foreach (var item in PresetDefs.Concat(LegacyDefs)) if (item.Key == trimmed) return item.Rgb;
        return trimmed.Length == 7 && trimmed[0] == '#' && uint.TryParse(trimmed.AsSpan(1), System.Globalization.NumberStyles.HexNumber, null, out var rgb) ? rgb : null;
    }

    /// <summary>色板：预设色 + 最近一次在色盘里选的颜色（只留一个，与预设重复时不再加）。</summary>
    public static IReadOnlyList<uint> Swatches(uint? custom) =>
        custom is { } color && !IsPreset(color) ? [.. PresetDefs.Select(preset => preset.Rgb), color & 0xFFFFFF] : [.. PresetDefs.Select(preset => preset.Rgb)];
}
