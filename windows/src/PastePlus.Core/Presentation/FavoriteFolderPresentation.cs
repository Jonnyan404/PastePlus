using PastePlus.Core.Models;
using PastePlus.Core.Search;

namespace PastePlus.Core.Presentation;

/// <summary>收藏夹列表筛选、菜单分组、网格尺寸与弹出位置计算（对齐 mac 版 HistoryPanelItems / FolderGridPopover）。</summary>
public static class FavoriteFolderPresentation
{
    public enum FolderGridPlacement
    {
        Above,
        Below,
        Side,
    }

    public static class FolderGridMetrics
    {
        public const double TileWidth = 108;
        public const double TileHeight = 112;
        public const double Spacing = 8;
        public const int MaxVisibleRows = 3;
        public const double GridInset = 4;
        public const double HeaderHeight = 28;
        public const double Padding = 12;
        public const double HeaderSpacing = 10;

        public static int Columns(int memberCount) => Math.Clamp(memberCount, 3, 5);

        public static int VisibleRows(int memberCount)
        {
            var cols = Columns(memberCount);
            var rows = Math.Max(1, (int)Math.Ceiling(Math.Max(1, memberCount) / (double)cols));
            return Math.Min(rows, MaxVisibleRows);
        }

        public static (double Width, double Height) ContentSize(int memberCount)
        {
            var cols = Columns(memberCount);
            var rows = VisibleRows(memberCount);
            var gridWidth = cols * TileWidth + (cols - 1) * Spacing;
            var gridHeight = rows * TileHeight + (rows - 1) * Spacing;
            var width = Padding * 2 + gridWidth + GridInset * 2;
            var height = Padding * 2 + HeaderHeight + HeaderSpacing + gridHeight + GridInset * 2;
            return (width, height);
        }
    }

    /// <summary>按搜索词过滤收藏夹并按最近更新倒序排列。</summary>
    public static IReadOnlyList<ClipboardGroupSummary> FilterGroups(IReadOnlyList<ClipboardGroupSummary> groups, string query)
    {
        var needle = SearchText.Normalize(query);
        IEnumerable<ClipboardGroupSummary> filtered = needle.Length == 0
            ? groups
            : groups.Where(summary => SearchText.Matches(needle, SearchText.Normalize(summary.Group.Name)));
        return filtered
            .OrderByDescending(summary => summary.Group.UpdatedAt)
            .ThenByDescending(summary => summary.Id)
            .ToList();
    }

    /// <summary>「收藏到」子菜单拆分：最近更新的几个直接列出，其余放进「更多收藏夹」按名称排序。</summary>
    public static (IReadOnlyList<ClipboardGroup> Recent, IReadOnlyList<ClipboardGroup> Others) SplitMenuGroups(
        IReadOnlyList<ClipboardGroupSummary> groups, int recentLimit = 5)
    {
        var recent = groups.Take(recentLimit).Select(s => s.Group).ToList();
        var others = groups.Skip(recentLimit)
            .Select(s => s.Group)
            .OrderBy(g => g.Name, StringComparer.CurrentCultureIgnoreCase)
            .ToList();
        return (recent, others);
    }

    /// <summary>
    /// 收藏夹网格窗口相对于锚点卡片的屏幕坐标（物理像素，左上角原点）。
    /// 卡片栏 / 晾衣架在上方或下方弹出；跟随光标小面板优先在右侧弹出，放不下翻到左侧。
    /// </summary>
    public static (int X, int Y, int Width, int Height) GridAnchorFrame(
        FolderGridPlacement placement,
        int anchorX, int anchorY, int anchorWidth, int anchorHeight,
        int popupWidth, int popupHeight,
        int areaX, int areaY, int areaWidth, int areaHeight,
        double scale = 1)
    {
        var gap = (int)Math.Round(8 * scale);
        var width = Math.Min(popupWidth, areaWidth);
        var height = Math.Min(popupHeight, areaHeight);
        var right = areaX + areaWidth;
        var bottom = areaY + areaHeight;

        int x;
        int y;
        if (placement == FolderGridPlacement.Side)
        {
            if (anchorX + anchorWidth + gap + width <= right) x = anchorX + anchorWidth + gap;
            else if (anchorX - gap - width >= areaX) x = anchorX - gap - width;
            else x = anchorX + anchorWidth - width;
            y = anchorY;
        }
        else
        {
            x = anchorX + (anchorWidth - width) / 2;
            if (placement == FolderGridPlacement.Above)
            {
                y = anchorY - gap - height;
                if (y < areaY && anchorY + anchorHeight + gap + height <= bottom)
                    y = anchorY + anchorHeight + gap;
            }
            else
            {
                y = anchorY + anchorHeight + gap;
                if (y + height > bottom && anchorY - gap - height >= areaY)
                    y = anchorY - gap - height;
            }
        }

        x = Math.Clamp(x, areaX, right - width);
        y = Math.Clamp(y, areaY, bottom - height);
        return (x, y, width, height);
    }
}
