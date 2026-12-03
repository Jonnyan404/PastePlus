using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Tests;

/// <summary>面板删除按钮与清空历史，对齐 mac 的 historyDeleteConfirmation* 行为测试。</summary>
public sealed class HistoryDeletionTests : IDisposable
{
    private readonly TestData.TempDirectory _dir = new();
    private readonly ManualClock _clock = new(new DateTimeOffset(2026, 11, 16, 8, 0, 0, TimeSpan.Zero));
    private readonly ImageFileStore _images;
    private readonly HistoryStore _store;

    public HistoryDeletionTests()
    {
        _images = new ImageFileStore(_dir.File("Images"));
        _store = HistoryStore.Open(_dir.File("database.sqlite3"), _images, _clock);
    }

    public void Dispose()
    {
        _store.Dispose();
        _dir.Dispose();
    }

    [Fact]
    public void ConfirmationDefaultsToCurrentTab()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var state = new HistoryDeleteConfirmation(HistoryFilter.TextAndLink, favorites: false, "文本");
        Assert.Equal(HistoryDeleteConfirmation.Choice.Cancel, state.FocusedChoice);
        Assert.False(state.DeleteAll || state.IncludeFavorites);
        Assert.Equal(new HistoryDeletion(HistoryFilter.TextAndLink), state.Deletion);
        Assert.Equal("删除全部文本记录？", state.Title);
        state.MoveFocus(toConfirm: true);
        Assert.Equal(HistoryDeleteConfirmation.Choice.Confirm, state.FocusedChoice);
        state.MoveFocus(toConfirm: false);
        Assert.Equal(HistoryDeleteConfirmation.Choice.Cancel, state.FocusedChoice);
        state.ToggleFocus();
        Assert.Equal(HistoryDeleteConfirmation.Choice.Confirm, state.FocusedChoice);

        state.SetIncludeFavorites(true);
        Assert.Equal(new HistoryDeletion(HistoryFilter.TextAndLink, includingFavorites: true), state.Deletion);
        state.SetDeleteAll(true);
        Assert.Equal(HistoryDeletion.All(includingFavorites: true), state.Deletion);
        Assert.Equal("删除全部历史记录？", state.Title);
        state.SetIncludeFavorites(false);
        Assert.Equal(HistoryDeletion.All(includingFavorites: false), state.Deletion);

        state.SetMatchingCount(0, state.Deletion);
        Assert.False(state.CanConfirm);
        Assert.Equal(HistoryDeleteConfirmation.Choice.Cancel, state.FocusedChoice);
        state.MoveFocus(toConfirm: true);
        Assert.Equal(HistoryDeleteConfirmation.Choice.Cancel, state.FocusedChoice);
        state.SetDeleteAll(false);
        Assert.Null(state.MatchingCount);
        Assert.True(state.CanConfirm);
    }

    [Fact]
    public void FavoritesAndAllScopes()
    {
        var favorites = new HistoryDeleteConfirmation(HistoryFilter.All, favorites: true, "收藏");
        Assert.Equal(new HistoryDeletion(favoritesOnly: true), favorites.Deletion);
        Assert.True(favorites.Deletion.IncludingFavorites);
        Assert.True(favorites.IncludeFavoritesLocked);
        favorites.SetDeleteAll(true);
        Assert.Equal(HistoryDeletion.All(includingFavorites: true), favorites.Deletion);

        var all = new HistoryDeleteConfirmation(HistoryFilter.All, favorites: false, "全部");
        Assert.False(all.ShowsDeleteAllOption);
        all.SetDeleteAll(true);
        Assert.False(all.DeleteAll);
        Assert.Equal(HistoryDeletion.All(includingFavorites: false), all.Deletion);
    }

    [Fact]
    public void StoreDeletesByCategoryAndKeepsFavoritesUnlessAsked()
    {
        var favorite = Upsert(Text("favorite text"));
        _store.SetFavorite(favorite.Id, _clock.GetUtcNow());
        Upsert(Text("plain text"));
        Upsert(Text("https://example.com"));
        var sharedImage = Upsert(Image(1));
        _store.SetFavorite(sharedImage.Id, _clock.GetUtcNow());
        var plainImage = Upsert(Image(2));

        var textOnly = new HistoryDeletion(HistoryFilter.TextAndLink);
        Assert.Equal(2, _store.CountRecords(textOnly));
        Assert.Equal(2, _store.DeleteRecords(textOnly));
        Assert.Equal(3, _store.Query(new HistoryQuery()).TotalCount);

        Assert.Equal(1, _store.DeleteRecords(new HistoryDeletion(HistoryFilter.Image)));
        Assert.Equal(0, _images.SizeOf(plainImage.ImagePath!));
        Assert.True(_images.SizeOf(sharedImage.ImagePath!) > 0, "收藏仍引用的图片不能删除");

        Assert.Equal(2, _store.DeleteRecords(new HistoryDeletion(favoritesOnly: true)));
        Assert.Equal(0, _store.Query(new HistoryQuery()).TotalCount);
        Assert.Equal(0, _images.SizeOf(sharedImage.ImagePath!));
    }

    [Fact]
    public void ClearAllRespectsFavoritesOption()
    {
        var favorite = Upsert(Text("keep me"));
        _store.SetFavorite(favorite.Id, _clock.GetUtcNow());
        Upsert(Text("drop me"));

        Assert.Equal(1, _store.DeleteRecords(HistoryDeletion.All(includingFavorites: false)));
        Assert.Equal(favorite.Id, Assert.Single(_store.Query(new HistoryQuery()).Records).Id);
        Assert.Equal(1, _store.DeleteRecords(HistoryDeletion.All(includingFavorites: true)));
        Assert.Equal(0, _store.CountRecords(HistoryDeletion.All(includingFavorites: true)));
    }

    [Fact]
    public void DeletionMatchesRecords()
    {
        var favorite = Text("a") with { FavoritedAt = _clock.GetUtcNow() };
        var link = Text("https://example.com");
        var textOnly = new HistoryDeletion(HistoryFilter.TextAndLink);
        Assert.False(textOnly.Matches(favorite));
        Assert.True(textOnly.Matches(link));
        Assert.True(new HistoryDeletion(favoritesOnly: true).Matches(favorite));
        Assert.False(new HistoryDeletion(favoritesOnly: true).Matches(link));
    }

    private ClipboardRecord Upsert(ClipboardRecord record)
    {
        _clock.Advance(TimeSpan.FromSeconds(1));
        _store.Upsert(record with { CreatedAt = _clock.GetUtcNow() }, ClipboardHistoryLimits.Default);
        return record;
    }

    private ClipboardRecord Text(string text) =>
        ClipboardRecordFactory.Create(new ClipboardPayload.Text(text), ClipboardHistoryLimits.Default, _clock.GetUtcNow());

    private ClipboardRecord Image(byte seed)
    {
        var png = TestData.Png(10, 10, seed);
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Image(png), ClipboardHistoryLimits.Default, _clock.GetUtcNow());
        _images.Write(record.ImagePath!, png);
        return record;
    }
}
