using System.Collections.Concurrent;

namespace PastePlus.App.Services;

/// <summary>
/// 诊断：统计还在内存里的临时窗口（截图、钉图、录屏、拼图、待办、长截图），写在“释放内存”那行日志后面。
/// 每个窗口持有一个令牌，窗口被回收时令牌的终结器把计数减一。窗口都关了、这些数字还随使用一直涨，
/// 就是有引用没断开（例如计时器回调，见 <c>UiTimer</c>）。
/// </summary>
internal static class LiveObjects
{
    private static readonly ConcurrentDictionary<string, int> Counts = new(StringComparer.Ordinal);

    public static Token Track(string kind)
    {
        Counts.AddOrUpdate(kind, 1, (_, count) => count + 1);
        return new Token(kind);
    }

    /// <summary>例如“截图 1，钉图 2”；没有时返回空字符串。</summary>
    public static string Describe() => string.Join("，", Counts
        .Where(pair => pair.Value > 0)
        .OrderBy(pair => pair.Key, StringComparer.Ordinal)
        .Select(pair => $"{pair.Key} {pair.Value}"));

    internal sealed class Token(string kind)
    {
        ~Token() => Counts.AddOrUpdate(kind, 0, (_, count) => count - 1);
    }
}
