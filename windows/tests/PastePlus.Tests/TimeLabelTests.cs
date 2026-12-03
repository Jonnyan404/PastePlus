using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class TimeLabelTests
{
    private static readonly DateTimeOffset Now = new(2026, 11, 2, 15, 0, 0, TimeSpan.Zero);

    [Fact]
    public void FormatsRelativeAgeLikeMac()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal("刚刚", TimeLabel.Format(Now.AddSeconds(-20), Now));
        Assert.Equal("5 分钟前", TimeLabel.Format(Now.AddMinutes(-5), Now));
        Assert.Equal("3 小时前", TimeLabel.Format(Now.AddHours(-3), Now));
        Assert.Equal("23 小时前", TimeLabel.Format(Now.AddHours(-23).AddMinutes(-59), Now));
        Assert.Equal("13 天前", TimeLabel.Format(Now.AddDays(-13), Now));
    }

    [Fact]
    public void FutureTimesCountAsJustNow()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal("刚刚", TimeLabel.Format(Now.AddMinutes(5), Now));
    }
}
