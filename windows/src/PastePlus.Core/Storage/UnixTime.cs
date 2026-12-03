namespace PastePlus.Core.Storage;

/// <summary>数据库里的时间统一存 Unix 秒（REAL），与 mac 版 timeIntervalSince1970 相同。</summary>
internal static class UnixTime
{
    public static double ToSeconds(DateTimeOffset value) =>
        (value.UtcTicks - DateTimeOffset.UnixEpoch.UtcTicks) / (double)TimeSpan.TicksPerSecond;

    public static DateTimeOffset FromSeconds(double seconds) =>
        DateTimeOffset.UnixEpoch.AddTicks((long)Math.Round(seconds * TimeSpan.TicksPerSecond));
}
