using PastePlus.Core.Models;

namespace PastePlus.Core.Presentation;

/// <summary>
/// 面板右上角删除按钮的二次确认状态，逐条对齐 mac 版 HistoryDeleteConfirmation。
/// 默认删除当前分类下的全部记录；勾选「删除全部历史记录」后改为清空整个历史。
/// 「同时删除收藏」决定收藏是否一起删除，收藏分类本身总是删除收藏。
/// 焦点默认停在取消按钮，左右方向键或 Tab 切换按钮，回车执行焦点所在的按钮。
/// </summary>
public sealed class HistoryDeleteConfirmation
{
    public enum Choice { Cancel, Confirm }

    private HistoryDeletion? _countedDeletion;
    private int? _countedValue;

    /// <param name="filter">当前分类；收藏分类传 <see cref="HistoryFilter.All"/> 并让 <paramref name="favorites"/> 为 true。</param>
    /// <param name="favorites">当前是否为收藏分类。</param>
    /// <param name="scopeTitle">分类名称，例如「文本」「图片」。</param>
    public HistoryDeleteConfirmation(HistoryFilter filter, bool favorites, string scopeTitle)
    {
        Filter = favorites ? HistoryFilter.All : filter;
        IsFavoritesScope = favorites;
        ScopeTitle = scopeTitle;
    }

    public HistoryFilter Filter { get; }
    public bool IsFavoritesScope { get; }
    public string ScopeTitle { get; }
    public bool DeleteAll { get; private set; }
    public bool IncludeFavorites { get; private set; }
    public Choice FocusedChoice { get; private set; } = Choice.Cancel;

    private bool IsAllScope => !IsFavoritesScope && Filter == HistoryFilter.All;

    /// <summary>已经是全部历史时不再提供「删除全部」。</summary>
    public bool ShowsDeleteAllOption => !IsAllScope;

    /// <summary>收藏分类总是删除收藏，不显示「同时删除收藏」。</summary>
    public bool IncludeFavoritesLocked => IsFavoritesScope;

    public bool EffectiveIncludeFavorites => IncludeFavoritesLocked || IncludeFavorites;

    public bool DeletesAllHistory => DeleteAll || IsAllScope;

    public HistoryDeletion Deletion =>
        DeletesAllHistory ? HistoryDeletion.All(EffectiveIncludeFavorites)
        : IsFavoritesScope ? new HistoryDeletion(favoritesOnly: true)
        : new HistoryDeletion(Filter, includingFavorites: IncludeFavorites);

    /// <summary>当前范围的记录数；统计中或范围刚变化时为 null。</summary>
    public int? MatchingCount => _countedDeletion == Deletion ? _countedValue : null;

    /// <summary>统计完成且没有可删除的记录时不能确认。</summary>
    public bool CanConfirm => MatchingCount != 0;

    public string Title => DeletesAllHistory ? L("删除全部历史记录？", "Delete all history?")
        : IsFavoritesScope ? L("删除全部收藏？", "Delete all starred items?")
        : L($"删除全部{ScopeTitle}记录？", $"Delete all {ScopeTitle} items?");

    public string Detail => MatchingCount switch
    {
        null => L("正在统计记录数量…", "Counting items…"),
        0 => L("没有可删除的记录。", "No items to delete."),
        var count => L($"将删除 {count} 条记录，删除后无法恢复。", count == 1 ? "1 item will be permanently deleted." : $"{count} items will be permanently deleted."),
    };

    public void SetMatchingCount(int? count, HistoryDeletion deletion)
    {
        _countedDeletion = deletion;
        _countedValue = count;
        if (!CanConfirm) FocusedChoice = Choice.Cancel;
    }

    public void SetDeleteAll(bool value)
    {
        if (!ShowsDeleteAllOption) return;
        DeleteAll = value;
        if (!CanConfirm) FocusedChoice = Choice.Cancel;
    }

    public void SetIncludeFavorites(bool value)
    {
        if (IncludeFavoritesLocked) return;
        IncludeFavorites = value;
        if (!CanConfirm) FocusedChoice = Choice.Cancel;
    }

    /// <summary>左键回到取消，右键移到确认；不可确认时焦点留在取消。</summary>
    public void MoveFocus(bool toConfirm) => FocusedChoice = toConfirm && CanConfirm ? Choice.Confirm : Choice.Cancel;

    public void ToggleFocus() => MoveFocus(FocusedChoice == Choice.Cancel);
}
