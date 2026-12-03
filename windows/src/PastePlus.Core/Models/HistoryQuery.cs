namespace PastePlus.Core.Models;

public enum HistoryFilter
{
    All,
    Text,
    Link,
    Image,
    /// <summary>面板里的“文本”标签同时包含纯文本和链接。</summary>
    TextAndLink,
    File,
}

public sealed record HistoryQuery(
    string Text = "",
    HistoryFilter Filter = HistoryFilter.All,
    bool FavoritesOnly = false,
    int Offset = 0,
    int Limit = 200,
    bool ExcludingFolderMembers = false);

public sealed record HistoryPage(
    IReadOnlyList<ClipboardRecord> Records,
    bool HasMore,
    int TotalCount);

public sealed record HistoryUsage(
    int RecordCount,
    long TextBytes,
    long ImageBytes,
    int ImageRecordCount);
