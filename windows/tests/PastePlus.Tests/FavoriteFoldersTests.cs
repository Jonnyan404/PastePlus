using PastePlus.Core.Models;
using PastePlus.Core.Platform;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Tests;

public sealed class FavoriteFoldersTests : IAsyncDisposable
{
    private readonly TestData.TempDirectory _dir = new();
    private readonly ManualClock _clock = new(new DateTimeOffset(2026, 11, 27, 10, 0, 0, TimeSpan.Zero));
    private readonly FakeClipboard _clipboard = new();
    private readonly FakePasteTarget _paste = new();
    private readonly ImageFileStore _images;
    private readonly HistoryStore _store;
    private readonly SettingsService _settings;
    private readonly HistoryService _service;

    public FavoriteFoldersTests()
    {
        _images = new ImageFileStore(_dir.File("Images"));
        _store = HistoryStore.Open(_dir.File("database.sqlite3"), _images, _clock);
        _settings = new SettingsService(_store);
        _service = new HistoryService(_store, _images, _settings, _clipboard, new FakeForeground(), _paste, _clock);
    }

    public async ValueTask DisposeAsync()
    {
        await _service.DisposeAsync();
        _store.Dispose();
        _dir.Dispose();
    }

    private ClipboardRecord AddText(string text)
    {
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Text(text), ClipboardHistoryLimits.Default, _clock.GetUtcNow());
        _store.Upsert(record, ClipboardHistoryLimits.Default);
        _clock.Advance(TimeSpan.FromSeconds(1));
        return record;
    }

    [Fact]
    public void PaletteAndDefaultNameMatchMacRules()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal(0, ClipboardGroupPalette.NextColorIndex([]));
        var g1 = new ClipboardGroup { Name = "A", ColorIndex = 7, CreatedAt = _clock.Now, UpdatedAt = _clock.Now };
        Assert.Equal(0, ClipboardGroupPalette.NextColorIndex([g1]));
        var g2 = new ClipboardGroup { Name = "B", ColorIndex = 2, CreatedAt = _clock.Now.AddSeconds(1), UpdatedAt = _clock.Now };
        Assert.Equal(3, ClipboardGroupPalette.NextColorIndex([g1, g2]));

        Assert.Equal("新收藏夹", ClipboardGroupPalette.DefaultName(null));
        var multiline = AddText("  第一行内容很长超过十六个字符限制的尾巴  \n第二行");
        Assert.Equal("第一行内容很长超过十六个字符限制", ClipboardGroupPalette.DefaultName(multiline));
    }

    [Fact]
    public void AddingToFolderAutoFavoritesAndUnfavoritingRemovesImmediately()
    {
        var r1 = AddText("alpha");
        var r2 = AddText("beta");
        var group = _service.CreateGroup("工作", 1, [r1.Id, r2.Id]);

        var groups = _service.Groups();
        var summary = Assert.Single(groups);
        Assert.Equal(2, summary.MemberCount);
        Assert.Equal([r1.Id, r2.Id], summary.PreviewRecords.Select(r => r.Id));

        // 放进收藏夹自动收藏
        var favRecords = _service.Query(new HistoryQuery(FavoritesOnly: true)).Records;
        Assert.Equal(2, favRecords.Count);
        Assert.All(favRecords, r => Assert.True(r.IsFavorite));

        // 移出单个收藏夹后仍保持收藏
        _service.SetGroupMembership([r2.Id], group.Id, isMember: false);
        Assert.Single(_service.GroupMembers(group.Id));
        var stillFav = _service.Query(new HistoryQuery(FavoritesOnly: true)).Records;
        Assert.Equal(2, stillFav.Count);

        // 取消收藏立即移出所有收藏夹（无二次确认）
        var favR1 = stillFav.Single(r => r.Id == r1.Id);
        _service.ToggleFavorite(favR1);
        Assert.Empty(_service.GroupMembers(group.Id));
        Assert.DoesNotContain(r1.Id, _service.GroupMembershipIndex().Keys);
        Assert.Single(_service.Query(new HistoryQuery(FavoritesOnly: true)).Records);
    }

    [Fact]
    public void DeletingGroupKeepsRecordsFavorited()
    {
        var r1 = AddText("keep");
        var group = _service.CreateGroup("临时", 0, [r1.Id], startCollecting: true);
        Assert.Equal(group.Id, _service.CollectingGroupId);

        _service.DeleteGroup(group.Id);

        Assert.Null(_service.CollectingGroupId);
        Assert.Empty(_service.Groups());
        var fav = Assert.Single(_service.Query(new HistoryQuery(FavoritesOnly: true)).Records);
        Assert.Equal(r1.Id, fav.Id);
    }

    [Fact]
    public void ExcludingFolderMembersFiltersOutGroupedRecordsUntilSearching()
    {
        var grouped = AddText("grouped item");
        var loose = AddText("loose item");
        _service.SetFavoriteBatch([loose], isFavorite: true);
        _service.CreateGroup("项目", 0, [grouped.Id]);

        var nonSearch = _service.Query(new HistoryQuery(FavoritesOnly: true, ExcludingFolderMembers: true));
        Assert.Equal([loose.Id], nonSearch.Records.Select(r => r.Id));

        var search = _service.Query(new HistoryQuery(Text: "grouped", FavoritesOnly: true, ExcludingFolderMembers: false));
        Assert.Equal([grouped.Id], search.Records.Select(r => r.Id));
    }

    [Fact]
    public async Task CollectingModeAutoAddsNewAndDuplicateRecordsAndSurvivesBudgets()
    {
        _settings.Update(s => s with { HistoryLimits = s.HistoryLimits with { MaximumRecordCount = 1 } });
        var old = AddText("normal-1");
        var group = _service.CreateGroup("收集箱", 2, [], startCollecting: true);

        _clipboard.Next = new ClipboardPayload.Text("collected-1");
        await _service.IngestCurrentAsync(null);
        _clock.Advance(TimeSpan.FromSeconds(1));
        _clipboard.Next = new ClipboardPayload.Text("collected-2");
        await _service.IngestCurrentAsync(null);

        // 即使条数上限为 1，收集进来的记录都已收藏且保留
        var members = _service.GroupMembers(group.Id);
        Assert.Equal(["collected-2", "collected-1"], members.Select(m => m.Text));

        // 重复内容再次复制也会保留身份并放进正在收集的收藏夹
        _service.StopCollecting();
        var secondGroup = _service.CreateGroup("第二个", 3, [], startCollecting: true);
        _clock.Advance(TimeSpan.FromSeconds(1));
        _clipboard.Next = new ClipboardPayload.Text("collected-1");
        await _service.IngestCurrentAsync(null);
        Assert.Contains(members[1].Id, _service.GroupMembers(secondGroup.Id).Select(m => m.Id));
    }

    [Fact]
    public void DeleteRecordsPreservesGroupedRecordsUnlessIncludingFavorites()
    {
        var grouped = AddText("in folder");
        var plain = AddText("plain");
        _service.CreateGroup("保留", 0, [grouped.Id]);

        var removedWithoutFav = _service.DeleteRecords(HistoryDeletion.All(includingFavorites: false));
        Assert.Equal(1, removedWithoutFav);
        Assert.Single(_service.Groups());
        Assert.Single(_service.Query(new HistoryQuery()).Records);

        var removedWithFav = _service.DeleteRecords(HistoryDeletion.All(includingFavorites: true));
        Assert.Equal(1, removedWithFav);
        Assert.Empty(_service.Groups());
        Assert.Empty(_service.Query(new HistoryQuery()).Records);
    }

    [Fact]
    public void BatchFavoriteAndDeleteWorkAcrossMultipleRecords()
    {
        var r1 = AddText("one");
        var r2 = AddText("two");
        var r3 = AddText("three");

        _service.SetFavoriteBatch([r1, r2], isFavorite: true);
        Assert.Equal(2, _service.Query(new HistoryQuery(FavoritesOnly: true)).TotalCount);

        var reloaded = _service.Query(new HistoryQuery()).Records;
        _service.SetFavoriteBatch(reloaded.Where(r => r.Id != r3.Id).ToList(), isFavorite: false);
        Assert.Equal(0, _service.Query(new HistoryQuery(FavoritesOnly: true)).TotalCount);

        Assert.Equal(2, _service.DeleteBatch([r1, r2]));
        Assert.Single(_service.Query(new HistoryQuery()).Records);
    }

    [Fact]
    public void PresentationFiltersSplitsAndPositionsGridFrames()
    {
        var g1 = new ClipboardGroupSummary
        {
            Group = new ClipboardGroup { Name = "Alpha", ColorIndex = 0, CreatedAt = _clock.Now, UpdatedAt = _clock.Now.AddSeconds(10) },
            MemberCount = 3,
        };
        var g2 = new ClipboardGroupSummary
        {
            Group = new ClipboardGroup { Name = "Beta", ColorIndex = 1, CreatedAt = _clock.Now, UpdatedAt = _clock.Now.AddSeconds(5) },
            MemberCount = 1,
        };
        var filtered = FavoriteFolderPresentation.FilterGroups([g2, g1], "alp");
        Assert.Equal([g1.Id], filtered.Select(g => g.Id));

        var all7 = Enumerable.Range(0, 7).Select(i => new ClipboardGroupSummary
        {
            Group = new ClipboardGroup { Name = $"G{7 - i}", ColorIndex = i, CreatedAt = _clock.Now, UpdatedAt = _clock.Now },
        }).ToList();
        var (recent, others) = FavoriteFolderPresentation.SplitMenuGroups(all7);
        Assert.Equal(5, recent.Count);
        Assert.Equal(["G1", "G2"], others.Select(g => g.Name));

        // 网格列数 3..5 与锚点方向翻转
        Assert.Equal(3, FavoriteFolderPresentation.FolderGridMetrics.Columns(1));
        Assert.Equal(4, FavoriteFolderPresentation.FolderGridMetrics.Columns(4));
        Assert.Equal(5, FavoriteFolderPresentation.FolderGridMetrics.Columns(9));

        var aboveFlipsBelow = FavoriteFolderPresentation.GridAnchorFrame(
            FavoriteFolderPresentation.FolderGridPlacement.Above,
            anchorX: 100, anchorY: 20, anchorWidth: 176, anchorHeight: 176,
            popupWidth: 360, popupHeight: 200,
            areaX: 0, areaY: 0, areaWidth: 1200, areaHeight: 800);
        Assert.True(aboveFlipsBelow.Y >= 196);

        var sideFlipsLeft = FavoriteFolderPresentation.GridAnchorFrame(
            FavoriteFolderPresentation.FolderGridPlacement.Side,
            anchorX: 900, anchorY: 100, anchorWidth: 160, anchorHeight: 40,
            popupWidth: 360, popupHeight: 200,
            areaX: 0, areaY: 0, areaWidth: 1200, areaHeight: 800);
        Assert.True(sideFlipsLeft.X + sideFlipsLeft.Width <= 900);
    }

    private sealed class FakeClipboard : IClipboard
    {
        public ClipboardPayload? Next { get; set; }
        public event EventHandler? Changed;
        public void RaiseChanged() => Changed?.Invoke(this, EventArgs.Empty);
        public Task<ClipboardPayload?> ReadAsync(ClipboardHistoryLimits limits) => Task.FromResult(Next);
        public void WriteText(string text) { }
        public Task WriteImageAsync(byte[] png) => Task.CompletedTask;
    }

    private sealed class FakePasteTarget : IPasteTarget
    {
        public WindowHandle CaptureForeground() => new(1);
        public Task<PasteOutcome> PasteIntoAsync(WindowHandle target) => Task.FromResult(PasteOutcome.Pasted);
    }

    private sealed class FakeForeground : IForegroundApp
    {
        public SourceApp? Current() => null;
    }
}
