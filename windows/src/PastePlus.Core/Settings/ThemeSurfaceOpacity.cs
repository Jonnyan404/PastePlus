using System.Collections.ObjectModel;

namespace PastePlus.Core.Settings;

/// <summary>
/// 半透明主题的表面不透明度（与 mac 版 ThemeSurfaceOpacity 保持一致）。
/// 0 保持主题原样，1 完全不透明。
/// </summary>
public static class ThemeSurfaceOpacity
{
    public static double Clamped(double value) =>
        double.IsFinite(value) ? Math.Clamp(value, 0, 1) : 0;

    /// <summary>按不透明度把原本的透明度往 1 推：<c>alpha + (1 - alpha) * solidity</c>。</summary>
    public static double Alpha(double alpha, double solidity)
    {
        var a = Math.Clamp(alpha, 0, 1);
        return a + (1 - a) * Clamped(solidity);
    }

    /// <summary>把不透明度吸附到 5% 步进。</summary>
    public static double Step(double value) =>
        Math.Round(Clamped(value) * 20.0) / 20.0;
}

/// <summary>
/// 按主题保存的表面不透明度映射，不可变且按值比较，供 <see cref="AppSettings"/> 记录相等性使用。
/// </summary>
public sealed class ThemeSurfaceSolidityMap : IEquatable<ThemeSurfaceSolidityMap>
{
    private static readonly AppTheme[] KnownThemes =
    [
        AppTheme.Ink,
        AppTheme.Paper,
        AppTheme.Blueprint,
        AppTheme.Glass,
        AppTheme.Pixel,
        AppTheme.Brutalism,
    ];

    public static ThemeSurfaceSolidityMap Empty { get; } = new(new Dictionary<AppTheme, double>());

    private readonly Dictionary<AppTheme, double> _entries;
    private readonly ReadOnlyDictionary<AppTheme, double> _readOnly;

    private ThemeSurfaceSolidityMap(Dictionary<AppTheme, double> entries)
    {
        _entries = entries;
        _readOnly = new ReadOnlyDictionary<AppTheme, double>(_entries);
    }

    public IReadOnlyDictionary<AppTheme, double> Entries => _readOnly;

    public double Get(AppTheme theme)
    {
        if (theme == AppTheme.System) return 0;
        return _entries.TryGetValue(theme, out var value) ? value : 0;
    }

    public ThemeSurfaceSolidityMap With(AppTheme theme, double solidity)
    {
        if (theme == AppTheme.System) return this;
        var clamped = ThemeSurfaceOpacity.Clamped(solidity);
        if (clamped <= 0)
        {
            if (!_entries.ContainsKey(theme)) return this;
            var reduced = new Dictionary<AppTheme, double>(_entries);
            reduced.Remove(theme);
            return reduced.Count == 0 ? Empty : new ThemeSurfaceSolidityMap(reduced);
        }

        if (_entries.TryGetValue(theme, out var existing) && existing.Equals(clamped)) return this;
        var next = new Dictionary<AppTheme, double>(_entries) { [theme] = clamped };
        return new ThemeSurfaceSolidityMap(next);
    }

    public bool Equals(ThemeSurfaceSolidityMap? other)
    {
        if (ReferenceEquals(this, other)) return true;
        if (other is null || _entries.Count != other._entries.Count) return false;
        foreach (var (theme, value) in _entries)
        {
            if (!other._entries.TryGetValue(theme, out var otherValue) || !value.Equals(otherValue)) return false;
        }
        return true;
    }

    public override bool Equals(object? obj) => obj is ThemeSurfaceSolidityMap other && Equals(other);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        foreach (var theme in KnownThemes)
        {
            if (_entries.TryGetValue(theme, out var value))
            {
                hash.Add(theme);
                hash.Add(value);
            }
        }
        return hash.ToHashCode();
    }
}
