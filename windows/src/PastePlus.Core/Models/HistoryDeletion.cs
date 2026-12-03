namespace PastePlus.Core.Models;

/// <summary>
/// 一次批量删除的历史范围，对应 mac 版 HistoryDeletion。
/// <see cref="Filter"/> 选分类；<see cref="FavoritesOnly"/> 为收藏分类，只删收藏；
/// 其他分类里 <see cref="IncludingFavorites"/> 决定收藏是否一起删除。
/// </summary>
public sealed record HistoryDeletion
{
    public HistoryDeletion(HistoryFilter filter = HistoryFilter.All, bool favoritesOnly = false, bool includingFavorites = false)
    {
        Filter = filter;
        FavoritesOnly = favoritesOnly;
        IncludingFavorites = favoritesOnly || includingFavorites;
    }

    public HistoryFilter Filter { get; }
    public bool FavoritesOnly { get; }
    public bool IncludingFavorites { get; }

    public static HistoryDeletion All(bool includingFavorites) => new(includingFavorites: includingFavorites);

    public bool Matches(ClipboardRecord record)
    {
        var kindMatches = Filter switch
        {
            HistoryFilter.Text => record.Kind == ClipboardKind.Text,
            HistoryFilter.Link => record.Kind == ClipboardKind.Link,
            HistoryFilter.Image => record.Kind == ClipboardKind.Image,
            HistoryFilter.File => record.Kind == ClipboardKind.File,
            HistoryFilter.TextAndLink => record.Kind is ClipboardKind.Text or ClipboardKind.Link,
            _ => true,
        };
        if (!kindMatches) return false;
        if (FavoritesOnly) return record.IsFavorite;
        return IncludingFavorites || !record.IsFavorite;
    }
}
