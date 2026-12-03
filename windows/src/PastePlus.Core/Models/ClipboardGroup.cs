using System.Globalization;

namespace PastePlus.Core.Models;

/// <summary>
/// 收藏夹：把同一主题的收藏归到一起，像浏览器书签的文件夹。界面上叫「收藏夹」，代码里沿用 group。
/// 放进收藏夹就意味着收藏；一条记录可以同时在多个收藏夹里。
/// 收藏夹只保存成员关系，删除收藏夹不会删除记录，记录仍是收藏。
/// </summary>
public sealed record ClipboardGroup
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public required string Name { get; init; }
    /// <summary>预设颜色的序号，见 <see cref="ClipboardGroupPalette"/>。</summary>
    public int ColorIndex { get; init; }
    public required DateTimeOffset CreatedAt { get; init; }
    /// <summary>加入成员、改名、改色时更新，决定收藏夹卡片的排序。</summary>
    public required DateTimeOffset UpdatedAt { get; init; }
}

/// <summary>收藏夹卡片需要的全部信息：收藏夹本身、成员数和前几个成员的预览。</summary>
public sealed record ClipboardGroupSummary
{
    public const int PreviewLimit = 4;

    public required ClipboardGroup Group { get; init; }
    public int MemberCount { get; init; }
    /// <summary>最近加入的几个成员，按加入时间倒序，最多 <see cref="PreviewLimit"/> 个。</summary>
    public IReadOnlyList<ClipboardRecord> PreviewRecords { get; init; } = [];

    public Guid Id => Group.Id;
}

/// <summary>收藏夹的预设颜色与命名规则，与 mac 版 ClipboardGroupPalette 对齐。</summary>
public static class ClipboardGroupPalette
{
    public const int Count = 8;

    /// <summary>预设色 RGB 值，顺序与 mac 版 ClipboardGroupColors.all 一一对应。</summary>
    public static readonly uint[] ColorRgb =
    [
        0x4285F5, // 蓝
        0xF26B45, // 橙
        0x33B373, // 绿
        0x9E66EB, // 紫
        0xED4D85, // 粉
        0x21A8B8, // 青
        0xE6AD21, // 黄
        0x8C94A3, // 灰
    ];

    public static string[] Names => IsEnglish
        ? ["Blue", "Orange", "Green", "Purple", "Pink", "Teal", "Yellow", "Gray"]
        : ["蓝", "橙", "绿", "紫", "粉", "青", "黄", "灰"];

    public static int Normalize(int index) => ((index % Count) + Count) % Count;

    /// <summary>新建收藏夹的颜色：接着最近新建的那个往后顺延，相邻的不会撞色。</summary>
    public static int NextColorIndex(IEnumerable<ClipboardGroup> groups)
    {
        var latest = groups.OrderByDescending(g => g.CreatedAt).FirstOrDefault();
        return latest is null ? 0 : Normalize(latest.ColorIndex + 1);
    }

    /// <summary>新建收藏夹的默认名称：取第一条成员内容第一行开头。</summary>
    public static string DefaultName(ClipboardRecord? record, int maxLength = 16)
    {
        var source = record?.Preview ?? "";
        var firstLine = source
            .Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries)
            .Select(line => line.Trim())
            .FirstOrDefault(line => line.Length > 0) ?? "";
        if (firstLine.Length == 0) return L("新收藏夹", "New Folder");
        var info = new StringInfo(firstLine);
        return info.LengthInTextElements <= maxLength ? firstLine : info.SubstringByTextElements(0, maxLength);
    }
}
