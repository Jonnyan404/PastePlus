using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using PastePlus.Core.Presentation;
using Windows.Foundation;

namespace PastePlus.App.Views;

internal sealed partial class ScreenshotWindow
{
    private CaptureAnnotation? _editing;
    private int? _textNumber;
    private uint _textColor;
    private bool _composing;
    private bool _updatingTextLayout;
    private TextBlock? _textPrefix;
    private Canvas? _selectedLayer;

    /// <summary>仅打开编辑器时填充文字；组词期间不回写内容、颜色或字号。</summary>
    private void BeginText(CapturePoint point, CaptureAnnotation? annotation = null)
    {
        _editing = annotation;
        _selectedId = annotation?.Id;
        _textStart = point;
        _textNumber = annotation is null ? (_numbered ? _document.NextNumber : null) : annotation.SequenceNumber;
        _textColor = annotation?.Color ?? _color;
        _text.FontSize = annotation is null ? _textSize : annotation.Size / Scale;
        _text.FontWeight = FontWeights.SemiBold;
        _text.Foreground = Palette.Brush(Palette.AnnotationColor(_textColor));
        _text.Text = annotation?.Text ?? "";
        _text.Visibility = Visibility.Visible;
        UpdateTextLayout();
        Redraw();
        _text.Focus(FocusState.Programmatic);
        _text.Select(_text.Text.Length, 0);
    }

    private void UpdateTextLayout()
    {
        if (_closing || _text.Visibility != Visibility.Visible || _composing || _updatingTextLayout) return;
        _updatingTextLayout = true;
        try
        {
            var width = _region.Width / Scale;
            var height = _region.Height / Scale;
            var bounds = CaptureTextLayout.Bounds(_text.Text, _textNumber, _text.FontSize,
                new CapturePoint(_textStart.X * width, _textStart.Y * height), width, height, editing: true);
            var prefixWidth = 0.0;
            if (_textNumber is { } number)
            {
                _textPrefix ??= new TextBlock { IsHitTestVisible = false };
                if (!_overlay.Children.Contains(_textPrefix)) _overlay.Children.Add(_textPrefix);
                _textPrefix.Text = CaptureAnnotation.SequenceLabel(number) + " ";
                _textPrefix.FontSize = _text.FontSize;
                _textPrefix.FontWeight = FontWeights.SemiBold;
                _textPrefix.Foreground = _text.Foreground;
                _textPrefix.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                prefixWidth = _textPrefix.DesiredSize.Width;
                _textPrefix.Visibility = Visibility.Visible;
                Canvas.SetLeft(_textPrefix, _region.X / Scale + bounds.X);
                Canvas.SetTop(_textPrefix, _region.Y / Scale + bounds.Y);
            }
            else if (_textPrefix is not null) _textPrefix.Visibility = Visibility.Collapsed;
            _text.Width = Math.Min(width, bounds.Width + CaptureTextBounds.HorizontalPadding * 2);
            _text.Height = Math.Min(height, bounds.Height + CaptureTextBounds.VerticalPadding * 2);
            _text.Padding = new Thickness(CaptureTextBounds.HorizontalPadding + prefixWidth, CaptureTextBounds.VerticalPadding,
                CaptureTextBounds.HorizontalPadding, CaptureTextBounds.VerticalPadding);
            Canvas.SetLeft(_text, _region.X / Scale + bounds.X - CaptureTextBounds.HorizontalPadding);
            Canvas.SetTop(_text, _region.Y / Scale + bounds.Y - CaptureTextBounds.VerticalPadding);
        }
        finally { _updatingTextLayout = false; }
    }

    /// <summary>超出高度时保留输入；整个编辑只写入一次撤销记录。</summary>
    private bool CommitText()
    {
        if (_text.Visibility != Visibility.Visible) return true;
        if (_composing) return false;
        var content = _text.Text.Trim();
        if (content.Length == 0) { CancelText(focus: false); return true; }
        var width = _region.Width / Scale;
        var height = _region.Height / Scale;
        var bounds = CaptureTextLayout.Bounds(content, _textNumber, _text.FontSize,
            new CapturePoint(_textStart.X * width, _textStart.Y * height), width, height, editing: false);
        if (!bounds.Fits(width, height))
        {
            _hint.Text = L("文字超出截图范围，请缩小字号或减少内容。", "Text exceeds the screenshot bounds. Reduce font size or shorten the text.");
            return false;
        }
        var annotation = new CaptureAnnotation(CaptureTool.Text, new(bounds.X / width, bounds.Y / height),
            new((bounds.X + bounds.Width) / width, (bounds.Y + bounds.Height) / height), _textColor, _text.FontSize * Scale, content, _textNumber);
        var editing = _editing;
        _editing = null;
        _text.Visibility = Visibility.Collapsed;
        if (_textPrefix is not null) _textPrefix.Visibility = Visibility.Collapsed;
        if (editing is null) _document.Add(annotation);
        else { annotation = annotation with { Id = editing.Id }; _document.Replace(annotation); }
        _selectedId = annotation.Id;
        _text.Text = "";
        ShowSelection();
        Redraw();
        return true;
    }

    private void CancelText(bool focus = true)
    {
        _editing = null;
        _text.Visibility = Visibility.Collapsed;
        if (_textPrefix is not null) _textPrefix.Visibility = Visibility.Collapsed;
        _text.Text = "";
        Redraw();
        if (focus) _overlay.Focus(FocusState.Programmatic);
    }

    private void DrawBadge(CaptureAnnotation annotation, Canvas layer)
    {
        var badge = CaptureSequenceBadge.For(annotation, _region.Width, _region.Height);
        var radius = badge.Radius / Scale;
        var color = Palette.AnnotationColor(annotation.Color);
        var darkLabel = (0.299 * color.R + 0.587 * color.G + 0.114 * color.B) / 255 > 0.7;
        var circle = new Border
        {
            Width = radius * 2, Height = radius * 2, CornerRadius = new CornerRadius(radius), Background = Palette.Brush(color),
            Child = new TextBlock
            {
                Text = annotation.SequenceNumber!.Value.ToString(), FontSize = badge.FontSize / Scale, FontWeight = FontWeights.Bold,
                Foreground = Palette.Brush(Palette.AnnotationColor(darkLabel ? 0x000000u : 0xFFFFFFu)),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            },
        };
        Canvas.SetLeft(circle, badge.CenterX / Scale - radius);
        Canvas.SetTop(circle, badge.CenterY / Scale - radius);
        layer.Children.Add(circle);
    }

    /// <summary>仅单击已有标注时呼吸一次，新建、文字提交和导出不显示额外选框。</summary>
    private void PulseSelected()
    {
        if (_closing) return;
        Redraw();
        if (_selectedLayer is null || !new Windows.UI.ViewManagement.UISettings().AnimationsEnabled) return;
        var visual = ElementCompositionPreview.GetElementVisual(_selectedLayer);
        var pulse = visual.Compositor.CreateScalarKeyFrameAnimation();
        pulse.InsertKeyFrame(0, 1);
        pulse.InsertKeyFrame(0.5f, 0.7f);
        pulse.InsertKeyFrame(1, 1);
        pulse.Duration = TimeSpan.FromMilliseconds(240);
        visual.StartAnimation("Opacity", pulse);
    }
}
