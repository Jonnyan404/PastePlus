using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Tests;

public class CleanupPlannerTests
{
    private const double Day = 86_400;
    private const double Now = 100 * Day;

    private static CleanupCandidate Item(string id, double ageDays, long text = 0, long image = 0, string? path = null, bool favorite = false) =>
        new(id, text, image, path, Now - ageDays * Day, favorite);

    [Fact]
    public void RemovesExpiredButKeepsFavorites()
    {
        var plan = CleanupPlanner.Plan(
            [Item("old", 40), Item("oldFavorite", 40, favorite: true), Item("new", 1)],
            ClipboardHistoryLimits.Default with { RetentionDays = 30 },
            Now);

        Assert.Equal(["old"], plan.Ids);
        Assert.Equal("保留时间", plan.Result.Reason);
    }

    [Fact]
    public void ZeroRetentionKeepsEverything()
    {
        var plan = CleanupPlanner.Plan([Item("ancient", 3000)], ClipboardHistoryLimits.Default with { RetentionDays = 0 }, Now);
        Assert.Empty(plan.Ids);
    }

    [Fact]
    public void RemovesOldestWhenOverCount()
    {
        var plan = CleanupPlanner.Plan(
            [Item("a", 3), Item("b", 2), Item("c", 1)],
            ClipboardHistoryLimits.Default with { MaximumRecordCount = 2 },
            Now);

        Assert.Equal(["a"], plan.Ids);
        Assert.Equal("记录条数", plan.Result.Reason);
    }

    [Fact]
    public void FavoritesDoNotCountTowardRecordLimit()
    {
        var plan = CleanupPlanner.Plan(
            [Item("fav1", 3, favorite: true), Item("fav2", 2, favorite: true), Item("normal", 1)],
            ClipboardHistoryLimits.Default with { MaximumRecordCount = 1 },
            Now);

        Assert.Empty(plan.Ids);
    }

    [Fact]
    public void SharedImageIsFreedOnlyWhenAllReferencesGo()
    {
        const long mb = 1024 * 1024;
        var limits = ClipboardHistoryLimits.Default with { MaximumImageDiskBytes = 1024 * mb, MaximumImageBytes = 512 * mb };
        var candidates = new[]
        {
            Item("a1", 5, image: 600 * mb, path: "a.png"),
            Item("a2", 4, image: 600 * mb, path: "a.png", favorite: true),
            Item("b", 3, image: 600 * mb, path: "b.png"),
        };

        var plan = CleanupPlanner.Plan(candidates, limits, Now);

        // a.png 最旧，普通记录 a1 被删；但收藏 a2 仍引用该文件，所以文件不能释放。
        Assert.Equal(["a1"], plan.Ids);
        Assert.Empty(plan.FreedImagePaths);
    }

    [Fact]
    public void ImageBudgetRemovesOldestFile()
    {
        const long mb = 1024 * 1024;
        var limits = ClipboardHistoryLimits.Default with { MaximumImageDiskBytes = 1024 * mb, MaximumImageBytes = 512 * mb };

        var plan = CleanupPlanner.Plan(
            [Item("a", 5, image: 600 * mb, path: "a.png"), Item("b", 3, image: 600 * mb, path: "b.png")],
            limits,
            Now);

        Assert.Equal(["a"], plan.Ids);
        Assert.Equal(["a.png"], plan.FreedImagePaths);
        Assert.Equal(600 * mb, plan.Result.ImageBytes);
    }
}
