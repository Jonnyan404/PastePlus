namespace PastePlus.Core.Presentation;

public readonly record struct CollageSlot(double X, double Y, double Width, double Height);

/// <summary>模板目录与 mac 一致，归一化布局供预览和 1–3 倍导出共用。</summary>
public static class CollageLayout
{
    public static string[] Titles => IsEnglish
        ? ["Single", "2 Columns", "2 Rows", "3 Columns", "3 Rows", "1 Left 2 Right", "1 Top 2 Bottom", "2×2 Grid", "6-Grid", "3×3 Grid"]
        : ["单张", "左右两分", "上下两分", "三列", "三行", "左一右二", "上一下二", "四宫格", "六宫格", "九宫格"];
    public static readonly (int Width, int Height)[] Aspects = [(1, 1), (3, 4), (4, 3), (9, 16), (16, 9)];
    public static CollageSlot[] Slots(int layout, bool landscape) => layout switch
    {
        0 => Grid(1, 1), 1 => Grid(2, 1), 2 => Grid(1, 2), 3 => Grid(3, 1), 4 => Grid(1, 3),
        5 => [new(0, 0, 2.0 / 3, 1), new(2.0 / 3, 0, 1.0 / 3, 0.5), new(2.0 / 3, 0.5, 1.0 / 3, 0.5)],
        6 => [new(0, 0, 1, 2.0 / 3), new(0, 2.0 / 3, 0.5, 1.0 / 3), new(0.5, 2.0 / 3, 0.5, 1.0 / 3)],
        7 => Grid(2, 2), 8 => landscape ? Grid(3, 2) : Grid(2, 3), 9 => Grid(3, 3),
        _ => throw new ArgumentOutOfRangeException(nameof(layout)),
    };

    private static CollageSlot[] Grid(int columns, int rows) => Enumerable.Range(0, columns * rows)
        .Select(index => new CollageSlot((index % columns) / (double)columns, (index / columns) / (double)rows, 1.0 / columns, 1.0 / rows)).ToArray();
}
