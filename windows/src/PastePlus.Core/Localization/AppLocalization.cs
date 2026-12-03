using System.Globalization;

namespace PastePlus.Core.Localization;

public enum AppLanguage
{
    System = 0,
    ZhHans = 1,
    En = 2,
}

public enum ResolvedAppLanguage
{
    ZhHans = 0,
    En = 1,
}

/// <summary>
/// 应用语言与中英文文案选择（Native AOT 友好，无反射）。
/// 与 macOS 版 AppLocalization 语义一致：默认跟随系统，非中文环境回落到英文。
/// </summary>
public static class AppLocalization
{
    private static volatile int _preference = (int)AppLanguage.System;
    private static readonly AsyncLocal<ResolvedAppLanguage?> Override = new();

    public static AppLanguage Preference => (AppLanguage)_preference;

    public static void SetPreference(AppLanguage language) => _preference = (int)language;

    public static ResolvedAppLanguage Resolve(AppLanguage language, string? uiCultureName = null) =>
        language switch
        {
            AppLanguage.ZhHans => ResolvedAppLanguage.ZhHans,
            AppLanguage.En => ResolvedAppLanguage.En,
            _ => (uiCultureName ?? CultureInfo.CurrentUICulture.Name).StartsWith("zh", StringComparison.OrdinalIgnoreCase)
                ? ResolvedAppLanguage.ZhHans
                : ResolvedAppLanguage.En,
        };

    public static ResolvedAppLanguage Current => Override.Value ?? Resolve(Preference);

    public static bool IsEnglish => Current == ResolvedAppLanguage.En;

    public static string L(string zh, string en) => IsEnglish ? en : zh;

    /// <summary>在当前异步流里临时固定解析后的语言，供并行单元测试隔离使用。</summary>
    public static IDisposable WithResolvedLanguage(ResolvedAppLanguage language)
    {
        var previous = Override.Value;
        Override.Value = language;
        return new Scope(previous);
    }

    public static string Encode(AppLanguage language) =>
        language switch
        {
            AppLanguage.ZhHans => "zh-Hans",
            AppLanguage.En => "en",
            _ => "system",
        };

    public static AppLanguage Decode(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return AppLanguage.System;
        var trimmed = value.Trim();
        if (trimmed.Equals("zh-Hans", StringComparison.OrdinalIgnoreCase)
            || trimmed.Equals("zh", StringComparison.OrdinalIgnoreCase))
        {
            return AppLanguage.ZhHans;
        }
        if (trimmed.Equals("en", StringComparison.OrdinalIgnoreCase))
        {
            return AppLanguage.En;
        }
        return AppLanguage.System;
    }

    private sealed class Scope(ResolvedAppLanguage? previous) : IDisposable
    {
        private bool _disposed;

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            Override.Value = previous;
        }
    }
}
