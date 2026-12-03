namespace PastePlus.Core.Presentation;

/// <summary>
/// 「跟随光标」面板的位置，移植自 mac 版 CursorPanelAnchor：优先放在指针右下方，
/// 放不下就翻到左侧或上方，再放不下就以指针为中心，最后夹回工作区内。
/// 坐标为屏幕像素，原点在左上角（与 mac 的左下角原点相反，所以“下方”是更大的 y）。
/// </summary>
public static class CursorPanelAnchor
{
    public const double Gap = 8;

    public static (int X, int Y, int Width, int Height) Frame(
        int cursorX, int cursorY, int preferredWidth, int preferredHeight,
        int areaX, int areaY, int areaWidth, int areaHeight, double scale = 1)
    {
        var gap = (int)Math.Round(Gap * scale);
        var width = Math.Min(preferredWidth, areaWidth);
        var height = Math.Min(preferredHeight, areaHeight);
        var right = areaX + areaWidth;
        var bottom = areaY + areaHeight;

        int x;
        if (cursorX + gap + width <= right) x = cursorX + gap;
        else if (cursorX - gap - width >= areaX) x = cursorX - gap - width;
        else x = cursorX - width / 2;
        x = Math.Clamp(x, areaX, right - width);

        int y;
        if (cursorY + gap + height <= bottom) y = cursorY + gap;
        else if (cursorY - gap - height >= areaY) y = cursorY - gap - height;
        else y = cursorY - height / 2;
        y = Math.Clamp(y, areaY, bottom - height);

        return (x, y, width, height);
    }
}
