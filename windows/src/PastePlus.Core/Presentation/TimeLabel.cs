namespace PastePlus.Core.Presentation;

/// <summary>历史卡片上的相对时间，规则与 mac 版 panelRelativeAge 一致：刚刚 / 5 分钟前 / 3 小时前 / 2 天前。</summary>
public static class TimeLabel
{
    public static string Format(DateTimeOffset time, DateTimeOffset now)
    {
        var elapsed = now - time;
        if (elapsed < TimeSpan.FromMinutes(1)) return L("刚刚", "Just now");
        if (elapsed < TimeSpan.FromHours(1))
        {
            var m = (int)elapsed.TotalMinutes;
            return L($"{m} 分钟前", $"{m}m ago");
        }
        if (elapsed < TimeSpan.FromDays(1))
        {
            var h = (int)elapsed.TotalHours;
            return L($"{h} 小时前", $"{h}h ago");
        }
        var d = (int)elapsed.TotalDays;
        return L($"{d} 天前", $"{d}d ago");
    }
}
