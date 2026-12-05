using PastePlus.Core.Models;

namespace PastePlus.Core.Settings;

/// <summary>
/// 历史面板与托盘菜单共用的标签枚举，原始值与 macOS 版 HistoryFilter 保持一致。
/// </summary>
public enum HistoryTab
{
    All,
    Favorites,
    Text,
    Link,
    Image,
    Todos,
    QrCodes,
}

public static class HistoryTabs
{
    public static readonly IReadOnlyList<HistoryTab> AllTabs =
    [
        HistoryTab.All,
        HistoryTab.Favorites,
        HistoryTab.Text,
        HistoryTab.Link,
        HistoryTab.Image,
        HistoryTab.Todos,
        HistoryTab.QrCodes,
    ];

    public static string RawValue(this HistoryTab tab) => tab switch
    {
        HistoryTab.All => "all",
        HistoryTab.Favorites => "favorites",
        HistoryTab.Text => "text",
        HistoryTab.Link => "link",
        HistoryTab.Image => "image",
        HistoryTab.Todos => "todos",
        HistoryTab.QrCodes => "qrCodes",
        _ => "all",
    };

    public static bool TryParse(string? raw, out HistoryTab tab)
    {
        switch (raw)
        {
            case "all":
                tab = HistoryTab.All;
                return true;
            case "favorites":
                tab = HistoryTab.Favorites;
                return true;
            case "text":
                tab = HistoryTab.Text;
                return true;
            case "link":
                tab = HistoryTab.Link;
                return true;
            case "image":
                tab = HistoryTab.Image;
                return true;
            case "todos":
                tab = HistoryTab.Todos;
                return true;
            case "qrCodes":
                tab = HistoryTab.QrCodes;
                return true;
            default:
                tab = default;
                return false;
        }
    }

    public static string Title(this HistoryTab tab) => tab switch
    {
        HistoryTab.All => L("全部", "All"),
        HistoryTab.Favorites => L("收藏", "Favorites"),
        HistoryTab.Text => L("文本", "Text"),
        HistoryTab.Link => L("链接", "Links"),
        HistoryTab.Image => L("图片", "Images"),
        HistoryTab.Todos => L("待办", "Todos"),
        HistoryTab.QrCodes => L("二维码", "QR"),
        _ => L("全部", "All"),
    };

    public static string Subtitle(this HistoryTab tab) => tab switch
    {
        HistoryTab.All => L("所有剪贴板记录", "All clipboard items"),
        HistoryTab.Favorites => L("星标记录与收藏夹", "Starred items & collections"),
        HistoryTab.Text => L("纯文本记录", "Plain text items"),
        HistoryTab.Link => L("网址与链接", "URLs & links"),
        HistoryTab.Image => L("图片与截图", "Images & screenshots"),
        HistoryTab.Todos => L("待办事项", "Todo items"),
        HistoryTab.QrCodes => L("已生成的二维码", "Generated QR codes"),
        _ => L("所有剪贴板记录", "All clipboard items"),
    };

    public static bool ShowsHistoryRecords(this HistoryTab tab) =>
        tab is not (HistoryTab.Todos or HistoryTab.QrCodes);

    public static bool ShowsGroupCards(this HistoryTab tab) =>
        tab == HistoryTab.Favorites;

    public static bool AllowsRecordSelection(this HistoryTab tab) =>
        tab.ShowsHistoryRecords();

    public static HistoryFilter QueryFilter(this HistoryTab tab) => tab switch
    {
        HistoryTab.Text => HistoryFilter.Text,
        HistoryTab.Link => HistoryFilter.Link,
        HistoryTab.Image => HistoryFilter.Image,
        _ => HistoryFilter.All,
    };

    public static bool FavoritesOnly(this HistoryTab tab) =>
        tab == HistoryTab.Favorites;

    public static HistoryQuery ToTrayQuery(this HistoryTab tab, string text = "", int offset = 0) => new(
        Text: text,
        Filter: tab.QueryFilter(),
        FavoritesOnly: tab.FavoritesOnly(),
        Offset: offset,
        Limit: tab == HistoryTab.Image ? 30 : 40);

    internal static bool IsKnown(HistoryTab tab) => tab is
        HistoryTab.All or
        HistoryTab.Favorites or
        HistoryTab.Text or
        HistoryTab.Link or
        HistoryTab.Image or
        HistoryTab.Todos or
        HistoryTab.QrCodes;
}

/// <summary>
/// 历史标签页的显示顺序与隐藏状态，不可变且按值比较，供 <see cref="AppSettings"/> 记录相等性使用。
/// </summary>
public sealed class HistoryTabSettings : IEquatable<HistoryTabSettings>
{
    public static HistoryTabSettings Default { get; } = Create(HistoryTabs.AllTabs, Array.Empty<HistoryTab>());

    private readonly HistoryTab[] _order;
    private readonly HistoryTab[] _hidden;
    private readonly HistoryTab[] _visibleTabs;
    private readonly HashSet<HistoryTab> _hiddenSet;

    private HistoryTabSettings(HistoryTab[] order, HistoryTab[] hidden, HistoryTab[] visibleTabs, HashSet<HistoryTab> hiddenSet)
    {
        _order = order;
        _hidden = hidden;
        _visibleTabs = visibleTabs;
        _hiddenSet = hiddenSet;
    }

    public IReadOnlyList<HistoryTab> Order => _order;

    public IReadOnlyList<HistoryTab> Hidden => _hidden;

    public IReadOnlyList<HistoryTab> VisibleTabs => _visibleTabs;

    public bool ContainsTodos => IsVisible(HistoryTab.Todos);

    public HistoryTab DefaultTab => _visibleTabs.Length > 0 ? _visibleTabs[0] : HistoryTab.All;

    public HistoryTab DefaultReturnTab => IsVisible(HistoryTab.All) ? HistoryTab.All : DefaultTab;

    public static HistoryTabSettings Create(IEnumerable<HistoryTab>? order, IEnumerable<HistoryTab>? hidden)
    {
        var normalizedOrder = new List<HistoryTab>(HistoryTabs.AllTabs.Count);
        var seenOrder = new HashSet<HistoryTab>();
        if (order is not null)
        {
            foreach (var tab in order)
            {
                if (HistoryTabs.IsKnown(tab) && seenOrder.Add(tab))
                    normalizedOrder.Add(tab);
            }
        }
        foreach (var tab in HistoryTabs.AllTabs)
        {
            if (seenOrder.Add(tab))
                normalizedOrder.Add(tab);
        }

        var rawHidden = new HashSet<HistoryTab>();
        if (hidden is not null)
        {
            foreach (var tab in hidden)
            {
                if (HistoryTabs.IsKnown(tab))
                    rawHidden.Add(tab);
            }
        }

        var normalizedHidden = new List<HistoryTab>(rawHidden.Count);
        foreach (var tab in normalizedOrder)
        {
            if (rawHidden.Contains(tab))
                normalizedHidden.Add(tab);
        }

        if (normalizedHidden.Count >= normalizedOrder.Count && normalizedOrder.Count > 0)
        {
            var first = normalizedOrder[0];
            normalizedHidden.Remove(first);
            rawHidden.Remove(first);
        }

        var visible = new List<HistoryTab>(normalizedOrder.Count - normalizedHidden.Count);
        foreach (var tab in normalizedOrder)
        {
            if (!rawHidden.Contains(tab))
                visible.Add(tab);
        }

        return new HistoryTabSettings(
            normalizedOrder.ToArray(),
            normalizedHidden.ToArray(),
            visible.ToArray(),
            rawHidden);
    }

    public bool IsVisible(HistoryTab tab) => HistoryTabs.IsKnown(tab) && !_hiddenSet.Contains(tab);

    public bool CanHide(HistoryTab tab) => IsVisible(tab) && _visibleTabs.Length > 1;

    public HistoryTabSettings Normalize() => this;

    public HistoryTabSettings SetVisible(HistoryTab tab, bool visible)
    {
        if (!HistoryTabs.IsKnown(tab)) return this;
        if (visible)
        {
            if (!_hiddenSet.Contains(tab)) return this;
            var nextHidden = new List<HistoryTab>(_hidden.Length - 1);
            foreach (var item in _hidden)
            {
                if (item != tab) nextHidden.Add(item);
            }
            return Create(_order, nextHidden);
        }

        if (!CanHide(tab)) return this;
        var addedHidden = new List<HistoryTab>(_hidden.Length + 1);
        addedHidden.AddRange(_hidden);
        addedHidden.Add(tab);
        return Create(_order, addedHidden);
    }

    public HistoryTabSettings Move(HistoryTab tab, int toOrderIndex)
    {
        var currentIndex = Array.IndexOf(_order, tab);
        if (currentIndex < 0) return this;
        var clamped = Math.Clamp(toOrderIndex, 0, _order.Length - 1);
        if (clamped == currentIndex) return this;

        var nextOrder = new List<HistoryTab>(_order);
        nextOrder.RemoveAt(currentIndex);
        nextOrder.Insert(clamped, tab);
        return Create(nextOrder, _hidden);
    }

    public HistoryTabSettings MoveBy(HistoryTab tab, int delta)
    {
        var currentIndex = Array.IndexOf(_order, tab);
        if (currentIndex < 0) return this;
        return Move(tab, currentIndex + delta);
    }

    public HistoryTab ResolveTab(HistoryTab? candidate) =>
        candidate is { } tab && IsVisible(tab) ? tab : DefaultTab;

    public HistoryTab AdvanceTab(HistoryTab current, int offset)
    {
        if (_visibleTabs.Length == 0) return HistoryTab.All;
        var currentIndex = Array.IndexOf(_visibleTabs, current);
        if (currentIndex < 0)
            return offset >= 0 ? _visibleTabs[0] : _visibleTabs[^1];

        var count = _visibleTabs.Length;
        var nextIndex = ((currentIndex + offset) % count + count) % count;
        return _visibleTabs[nextIndex];
    }

    public HistoryTab? TabAtShortcutNumber(int number) =>
        number >= 1 && number <= _visibleTabs.Length ? _visibleTabs[number - 1] : null;

    public bool Equals(HistoryTabSettings? other)
    {
        if (ReferenceEquals(this, other)) return true;
        if (other is null || _order.Length != other._order.Length || _hidden.Length != other._hidden.Length)
            return false;

        for (var i = 0; i < _order.Length; i++)
        {
            if (_order[i] != other._order[i]) return false;
        }
        for (var i = 0; i < _hidden.Length; i++)
        {
            if (_hidden[i] != other._hidden[i]) return false;
        }
        return true;
    }

    public override bool Equals(object? obj) => obj is HistoryTabSettings other && Equals(other);

    public override int GetHashCode()
    {
        var hash = new HashCode();
        foreach (var tab in _order) hash.Add(tab);
        hash.Add(_hidden.Length);
        foreach (var tab in _hidden) hash.Add(tab);
        return hash.ToHashCode();
    }

    public static bool operator ==(HistoryTabSettings? left, HistoryTabSettings? right) =>
        ReferenceEquals(left, right) || (left is not null && left.Equals(right));

    public static bool operator !=(HistoryTabSettings? left, HistoryTabSettings? right) =>
        !(left == right);
}

public enum TodoShortcutAction
{
    ToggleStandaloneTodoPanel,
    ShowHistoryOnTodos,
    SwitchVisibleHistoryToTodos,
    HideHistoryPanel,
}

public static class TodoShortcutRoutingPolicy
{
    public static TodoShortcutAction Resolve(
        bool openTodoInHistoryPanel,
        HistoryTabSettings historyTabs,
        bool historyPanelVisible,
        HistoryTab currentHistoryTab)
    {
        if (!openTodoInHistoryPanel || historyTabs is null || !historyTabs.ContainsTodos)
            return TodoShortcutAction.ToggleStandaloneTodoPanel;
        if (!historyPanelVisible)
            return TodoShortcutAction.ShowHistoryOnTodos;
        if (currentHistoryTab != HistoryTab.Todos)
            return TodoShortcutAction.SwitchVisibleHistoryToTodos;
        return TodoShortcutAction.HideHistoryPanel;
    }
}
