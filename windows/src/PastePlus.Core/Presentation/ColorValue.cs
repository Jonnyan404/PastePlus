using System.Globalization;

namespace PastePlus.Core.Presentation;

/// <summary>sRGB 颜色，各通道 0–255。</summary>
public readonly record struct ColorValue(byte R, byte G, byte B)
{
    /// <summary>
    /// 整段文本只是一个颜色值时返回该颜色，规则与 mac 版 PickedColorParsing 一致：
    /// #RGB / #RRGGBB / #RRGGBBAA（也接受 0x 前缀）、rgb(…)/rgba(…)、"170, 187, 204"。
    /// </summary>
    public static ColorValue? Parse(string? text)
    {
        var trimmed = text?.Trim();
        if (string.IsNullOrEmpty(trimmed) || trimmed.Length > 64) return null;
        return ParseHex(trimmed) ?? ParseRgbFunction(trimmed) ?? ParseComponents(trimmed);
    }

    /// <summary>浅色底上用深色文字，深色底上用浅色文字。</summary>
    public bool PrefersDarkForeground => RelativeLuminance > 0.55;

    private double RelativeLuminance => 0.2126 * Linear(R) + 0.7152 * Linear(G) + 0.0722 * Linear(B);

    private static double Linear(byte channel)
    {
        var s = channel / 255.0;
        return s <= 0.03928 ? s / 12.92 : Math.Pow((s + 0.055) / 1.055, 2.4);
    }

    private static ColorValue? ParseHex(string text)
    {
        string digits;
        if (text.StartsWith('#')) digits = text[1..];
        else if (text.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) digits = text[2..];
        else return null; // 必须带 # 或 0x，避免把普通单词当成颜色
        if (!digits.All(Uri.IsHexDigit)) return null;
        return digits.Length switch
        {
            3 => new ColorValue(Hex($"{digits[0]}{digits[0]}"), Hex($"{digits[1]}{digits[1]}"), Hex($"{digits[2]}{digits[2]}")),
            6 or 8 => new ColorValue(Hex(digits[..2]), Hex(digits[2..4]), Hex(digits[4..6])), // 透明度只用于预览，忽略
            _ => null,
        };
    }

    private static ColorValue? ParseRgbFunction(string text)
    {
        if (!text.StartsWith("rgb", StringComparison.OrdinalIgnoreCase)) return null;
        var open = text.IndexOf('(');
        var close = text.LastIndexOf(')');
        if (open < 0 || close <= open) return null;
        var parts = text[(open + 1)..close].Split(',', StringSplitOptions.TrimEntries);
        return parts.Length >= 3 ? FromChannels(parts[0], parts[1], parts[2]) : null;
    }

    private static ColorValue? ParseComponents(string text)
    {
        var parts = text.Split(',', StringSplitOptions.TrimEntries);
        return parts.Length == 3 ? FromChannels(parts[0], parts[1], parts[2]) : null;
    }

    private static ColorValue? FromChannels(string r, string g, string b) =>
        Channel(r) is { } red && Channel(g) is { } green && Channel(b) is { } blue ? new ColorValue(red, green, blue) : null;

    /// <summary>"170" 或 CSS 百分比 "66.6%"。</summary>
    private static byte? Channel(string raw)
    {
        if (raw.EndsWith('%'))
        {
            return double.TryParse(raw[..^1], NumberStyles.Float, CultureInfo.InvariantCulture, out var percent)
                && double.IsFinite(percent)
                ? Clamp(Math.Round(percent / 100 * 255, MidpointRounding.AwayFromZero))
                : null;
        }
        return double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out var value)
            && double.IsFinite(value)
            ? Clamp(Math.Round(value, MidpointRounding.AwayFromZero))
            : null;
    }

    private static byte Clamp(double value) => (byte)Math.Clamp(value, 0, 255);

    private static byte Hex(string pair) => byte.Parse(pair, NumberStyles.HexNumber, CultureInfo.InvariantCulture);
}
