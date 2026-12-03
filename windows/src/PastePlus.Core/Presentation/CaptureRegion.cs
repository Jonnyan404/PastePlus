namespace PastePlus.Core.Presentation;

/// <summary>截图选区使用原始像素坐标，拖动方向不影响结果。</summary>
public readonly record struct CaptureRegion(int X, int Y, int Width, int Height)
{
    public bool IsValid => Width >= 2 && Height >= 2;

    /// <summary>整体拖动只移动选区，尺寸保持不变且不越出原始画面。</summary>
    public CaptureRegion Moved(double deltaX, double deltaY, int width, int height) => this with
    {
        X = (int)Math.Round(Math.Clamp(X + deltaX, 0, Math.Max(0, width - Width))),
        Y = (int)Math.Round(Math.Clamp(Y + deltaY, 0, Math.Max(0, height - Height))),
    };

    public static CaptureRegion FromDrag(double startX, double startY, double endX, double endY, int width, int height)
    {
        var left = (int)Math.Floor(Math.Clamp(Math.Min(startX, endX), 0, width));
        var top = (int)Math.Floor(Math.Clamp(Math.Min(startY, endY), 0, height));
        var right = (int)Math.Ceiling(Math.Clamp(Math.Max(startX, endX), 0, width));
        var bottom = (int)Math.Ceiling(Math.Clamp(Math.Max(startY, endY), 0, height));
        return new CaptureRegion(left, top, right - left, bottom - top);
    }
}
