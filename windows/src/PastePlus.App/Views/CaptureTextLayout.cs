using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using PastePlus.Core.Presentation;
using Windows.Foundation;

namespace PastePlus.App.Views;

/// <summary>原生文字测量、预览、命中和导出共用宽高；编号独占首列，换行正文保持对齐。</summary>
internal static class CaptureTextLayout
{
    public static CaptureTextBounds Bounds(string text, int? number, double fontSize, CapturePoint anchor, double width, double height, bool editing)
    {
        var annotation = new CaptureAnnotation(CaptureTool.Text, default, default, 0, fontSize, text.Length == 0 ? L("说明", "Text") : text, number);
        var natural = new TextBlock { Text = annotation.DisplayText, FontSize = fontSize, FontWeight = FontWeights.SemiBold };
        natural.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var available = CaptureTextBounds.AvailableWidth(anchor.X, width);
        var measuredWidth = Math.Min(available, Math.Max(editing ? 160 : 28, Math.Ceiling(natural.DesiredSize.Width) + (editing ? fontSize : 1)));
        var content = Visual(annotation, measuredWidth, fontSize, Palette.Brush(Palette.Paper.TextPrimary));
        content.Measure(new Size(measuredWidth, double.PositiveInfinity));
        return CaptureTextBounds.Place(anchor, width, height, measuredWidth, Math.Ceiling(content.DesiredSize.Height));
    }

    public static Grid Visual(CaptureAnnotation annotation, double width, double fontSize, Brush brush)
    {
        var grid = new Grid { Width = width };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (annotation.SequenceNumber is { } number)
            grid.Children.Add(new TextBlock { Text = CaptureAnnotation.SequenceLabel(number) + " ", FontSize = fontSize, FontWeight = FontWeights.SemiBold, Foreground = brush });
        var body = new TextBlock { Text = annotation.Text, FontSize = fontSize, FontWeight = FontWeights.SemiBold, Foreground = brush, TextWrapping = TextWrapping.Wrap };
        Grid.SetColumn(body, 1);
        grid.Children.Add(body);
        return grid;
    }
}
