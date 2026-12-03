namespace PastePlus.Core.Presentation;

/// <summary>文字布局以有效像素计算，靠边时向内避让，过高时保留草稿而非裁掉内容。</summary>
public readonly record struct CaptureTextBounds(double X, double Y, double Width, double Height)
{
    public const double HorizontalPadding = 8;
    public const double VerticalPadding = 5;

    public static double AvailableWidth(double anchorX, double selectionWidth) =>
        Math.Min(Math.Max(1, selectionWidth - HorizontalPadding * 2), Math.Max(160, selectionWidth - anchorX - HorizontalPadding));

    public static CaptureTextBounds Place(CapturePoint anchor, double selectionWidth, double selectionHeight, double width, double height) =>
        new(Math.Max(HorizontalPadding, Math.Min(anchor.X, selectionWidth - HorizontalPadding - Math.Max(160, width))),
            Math.Max(VerticalPadding, Math.Min(anchor.Y, selectionHeight - VerticalPadding - height)), width, height);

    public bool Fits(double selectionWidth, double selectionHeight) =>
        X + Width + HorizontalPadding <= selectionWidth && Y + Height + VerticalPadding <= selectionHeight;
}
