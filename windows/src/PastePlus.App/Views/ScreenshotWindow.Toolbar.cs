using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using Windows.Foundation;
using Windows.UI;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 截图工具条与选区外观，对应 mac 版 ScreenshotOverlayView 的 toolbar / dimOverlay / selectionChrome：
/// 选区外压暗 50%，选区描强调色边、四角四边有拖拽圆点，上方显示尺寸；
/// 工具条居中在选区下方，第一行是工具和操作，第二行是当前工具的选项和输出样式（圆角、间距、阴影）。
/// </summary>
internal sealed partial class ScreenshotWindow
{
    private const double ToolbarMinimumWidth = 720;
    private const double ScreenMargin = 12;

    private static class CaptureIcons
    {
        public const string Line = "";
        public const string Pen = "";
        public const string Rectangle = "";
        public const string Arrow = ""; // 向右箭头，旋转 -45° 后是 mac 的 arrow.up.right
        public const string Mosaic = "";
        public const string Text = "";
        public const string Record = "";
        public const string LongScreenshot = "";
        public const string Ocr = "";
        public const string Copy = "";
        public const string Cancel = "";
        public const string Stroke = "";
        public const string Corner = "";
        public const string Padding = "";
        public const string Shadow = "";
    }

    private CaptureChrome _chrome = null!;
    private readonly Dictionary<CaptureTool, CaptureButton> _toolButtons = [];
    private CaptureButton _undoButton = null!;
    private CaptureButton _redoButton = null!;
    private CaptureButton _pickButton = null!;
    private CaptureButton _ocrButton = null!;
    private CaptureButton _recordButton = null!;
    private StackPanel _options = null!;
    private Grid _toolbarHost = null!;
    private Microsoft.UI.Xaml.Shapes.Path _mask = null!;
    private Microsoft.UI.Xaml.Shapes.Path _paddingRing = null!;
    private readonly MutableRingGeometry _maskGeometry = new();
    private readonly MutableRingGeometry _paddingGeometry = new();
    private Rectangle _paddingOutline = null!;
    private readonly List<Ellipse> _handles = [];
    private bool _handlesShown;
    private Border _sizeLabel = null!;
    private TextBlock _sizeText = null!;
    private (int Width, int Height, int Level, int Count, CaptureSnapTargetKind Kind, bool Hint) _sizeTextKey = (-1, -1, -1, -1, default, false);
    private Rect _sizeLabelAnchor;
    private double _sizeLabelPadding;
    private double _mosaicBlock = 12;

    private Border BuildToolbar()
    {
        _chrome = new CaptureChrome(_palette);
        var tools = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, HorizontalAlignment = HorizontalAlignment.Center };
        foreach (var (tool, glyph, title) in new[]
        {
            (CaptureTool.Line, CaptureIcons.Line, L("直线：绘制直线标注（L）", "Line: draw straight line annotations (L)")),
            (CaptureTool.Pen, CaptureIcons.Pen, L("画笔：自由手绘标注（B）", "Pen: freehand draw annotations (B)")),
            (CaptureTool.Rectangle, CaptureIcons.Rectangle, L("矩形：框选高亮重点区域（R）", "Rectangle: highlight areas with a box (R)")),
            (CaptureTool.Arrow, CaptureIcons.Arrow, L("箭头：用箭头指向重点（A）", "Arrow: point to details with an arrow (A)")),
            (CaptureTool.Mosaic, CaptureIcons.Mosaic, L("马赛克：涂抹遮挡敏感信息（M）", "Mosaic: pixelate sensitive content (M)")),
            (CaptureTool.Text, CaptureIcons.Text, L("文字：在截图上添加文字说明（T）", "Text: add text labels to the capture (T)")),
        })
        {
            var button = _chrome.ToolButton(glyph, title, () => SetTool(tool));
            if (tool == CaptureTool.Arrow && button.Element.Child is FontIcon arrow)
            {
                arrow.RenderTransformOrigin = new Point(0.5, 0.5);
                arrow.RenderTransform = new RotateTransform { Angle = -45 };
            }
            _toolButtons.Add(tool, button);
            tools.Children.Add(button.Element);
        }
        tools.Children.Add(_chrome.Divider());
        _pickButton = _chrome.ToolButton(Icons.Palette, PickerTooltip(active: false), TogglePicker);
        tools.Children.Add(_pickButton.Element);
        tools.Children.Add(_chrome.Divider());
        _undoButton = _chrome.ToolButton(Icons.Undo, L("撤销：撤回上一步标注（Ctrl+Z）", "Undo: revert last annotation (Ctrl+Z)"), () => { if (CommitText()) { _document.Undo(); Redraw(); } });
        _redoButton = _chrome.ToolButton(Icons.Redo, L("重做：恢复已撤销的标注（Ctrl+Y / Ctrl+Shift+Z）", "Redo: restore undone annotation (Ctrl+Y / Ctrl+Shift+Z)"), () => { if (CommitText()) { _document.Redo(); Redraw(); } });
        tools.Children.Add(_undoButton.Element);
        tools.Children.Add(_redoButton.Element);
        tools.Children.Add(_chrome.ToolButton(Icons.Download, L("保存：导出为 PNG 图片（Ctrl+S）", "Save: export as PNG image (Ctrl+S)"), SafeAsync("保存截图失败", () => CompleteAsync("save"))).Element);
        _recordButton = _chrome.ToolButton(CaptureIcons.Record, L("录屏：录制选区并导出 MP4 / GIF", "Record: record region to MP4 / GIF"), ShowRecordSettings);
        _recordButton.Enabled = !_imageMode;
        tools.Children.Add(_recordButton.Element);
        var longButton = _chrome.ToolButton(CaptureIcons.LongScreenshot, L("长截图：滚动选区内容并自动拼接", "Scrolling Capture: scroll region and auto-stitch"), SafeAsync("启动长截图失败", BeginScrollingCaptureAsync));
        longButton.Enabled = !_imageMode;
        tools.Children.Add(longButton.Element);
        _ocrButton = _chrome.ToolButton(CaptureIcons.Ocr, L("识别文字：OCR 提取截图中的文字", "OCR: extract text from the capture"), SafeAsync("识别文字失败", RecognizeAsync));
        tools.Children.Add(_ocrButton.Element);
        var pinKey = _settings.Current.PinHotKey;
        var copyKey = _settings.Current.CopyHotKey;
        tools.Children.Add(_chrome.ToolButton(Icons.Pin, pinKey.IsAssigned
            ? L($"钉到屏幕：将截图置顶悬浮在桌面（{pinKey}）", $"Pin: float capture above other windows ({pinKey})")
            : L("钉到屏幕：将截图置顶悬浮在桌面", "Pin: float capture above other windows"), SafeAsync("贴图失败", () => CompleteAsync("pin"))).Element);
        var copy = _chrome.ToolButton(CaptureIcons.Copy, L(
            $"复制：复制到剪贴板（{(copyKey.IsAssigned ? copyKey + " / " : "")}Enter / 双击选区）",
            $"Copy: copy capture to clipboard ({(copyKey.IsAssigned ? copyKey + " / " : "")}Enter / Double-click)"), SafeAsync("复制截图失败", () => CompleteAsync("copy")));
        copy.Selected = true; // mac 用强调色标出主操作
        tools.Children.Add(copy.Element);
        tools.Children.Add(_chrome.ToolButton(CaptureIcons.Cancel, L("取消：退出截图并放弃标注（Esc）", "Cancel: exit capture and discard annotations (Esc)"), _finish).Element);

        _options = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Height = 24, HorizontalAlignment = HorizontalAlignment.Center };
        var rows = new StackPanel { Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center };
        rows.Children.Add(tools);
        rows.Children.Add(_options);

        _toolbarHost = _chrome.Panel(rows, new Thickness(10, 8, 10, 8));
        var toolbar = new Border { Child = _toolbarHost, Visibility = Visibility.Collapsed };
        toolbar.PointerPressed += (_, args) => args.Handled = true;
        toolbar.PointerMoved += (_, args) => args.Handled = true;
        toolbar.DoubleTapped += (_, args) => args.Handled = true;
        toolbar.SizeChanged += (_, _) => PlaceToolbar();
        return toolbar;
    }

    /// <summary>第二行：当前工具的选项（mac toolSpecificOptions）+ 分隔线 + 圆角 / 间距 / 阴影。</summary>
    private void BuildOptions()
    {
        _options.Children.Clear();
        switch (_tool)
        {
            case CaptureTool.Text:
                _options.Children.Add(_chrome.SliderChip(CaptureIcons.Text, L("字号", "Size"), 10, 72, _textSize, 56, value =>
                {
                    if (_composing) return;
                    _textSize = Math.Round(value);
                    if (_text.Visibility == Visibility.Visible) { _text.FontSize = _textSize; UpdateTextLayout(); }
                    _toolSizesDirty = true;
                    _toolSizesDebouncer.Restart();
                }));
                _options.Children.Add(ColorChip());
                _options.Children.Add(NumberChip());
                break;
            case CaptureTool.Mosaic:
                _options.Children.Add(_chrome.SliderChip(CaptureIcons.Mosaic, L("颗粒", "Block"), 6, 40, _mosaicBlock, 56, value => _mosaicBlock = Math.Round(value)));
                break;
            default:
                _options.Children.Add(_chrome.SliderChip(CaptureIcons.Stroke, L("粗细", "Stroke"), 1, 20, _size, 56, value =>
                {
                    _size = Math.Round(value);
                    _toolSizesDirty = true;
                    _toolSizesDebouncer.Restart();
                }, value => $"{Math.Round(value):0}"));
                if (_tool is CaptureTool.Line or CaptureTool.Pen) _options.Children.Add(LineStyleChip());
                if (_tool == CaptureTool.Arrow)
                    _options.Children.Add(_chrome.ToggleChip(_chrome.Text("⤴", 11, _chrome.LabelColor), L("弧度", "Curve"), _curved, value => _curved = value, L("弧形箭头", "Curved arrow")));
                if (_tool is CaptureTool.Line or CaptureTool.Rectangle or CaptureTool.Arrow) _options.Children.Add(NumberChip());
                if (_tool == CaptureTool.Rectangle)
                    _options.Children.Add(_chrome.SliderChip(CaptureIcons.Corner, L("圆角", "Radius"), 0, 40, _cornerRadius, 48, value =>
                    {
                        _cornerRadius = Math.Round(value);
                        _annotationPrefsDirty = true;
                        _annotationPrefsDebouncer.Restart();
                    }, value => $"{Math.Round(value):0}"));
                _options.Children.Add(ColorChip());
                break;
        }
        _options.Children.Add(_chrome.Divider());
        _options.Children.Add(_chrome.SliderChip(CaptureIcons.Corner, L("圆角", "Radius"), 0, 120, _outputRadius, 48, value =>
        {
            _outputRadius = Math.Round(value);
            ApplyOutputPreview();
            _outputStyleDirty = true;
            _outputStyleDebouncer.Restart();
        }));
        _options.Children.Add(_chrome.SliderChip(CaptureIcons.Padding, L("间距", "Padding"), 0, 120, _outputPadding, 48, value =>
        {
            _outputPadding = (int)Math.Round(value);
            ApplyOutputPreview();
            _outputStyleDirty = true;
            _outputStyleDebouncer.Restart();
        }));
        _options.Children.Add(_chrome.ToggleChip(Glyph(CaptureIcons.Shadow, 10, _chrome.LabelColor), L("阴影", "Shadow"), _outputShadow, value =>
        {
            _outputShadow = value;
            ApplyOutputPreview();
            SaveOutputStyle();
        }, L("阴影", "Shadow")));
    }

    /// <summary>
    /// 色板（mac colorPickerChip）：6 个预设色 + 最近一次在色盘里选的颜色，最后是色盘按钮。
    /// 色盘打开时可以一直选，色板原地刷新，不重建整行（否则弹出框会因为按钮被替换而关掉）。
    /// </summary>
    private Border ColorChip()
    {
        var swatches = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 1 };
        void Refresh()
        {
            swatches.Children.Clear();
            foreach (var rgb in AnnotationColors.Swatches(_customColor))
            {
                var selected = rgb == _color;
                var swatch = new Ellipse
                {
                    Width = 9, Height = 9, Fill = Palette.Brush(Palette.AnnotationColor(rgb)),
                    Stroke = Palette.Brush(selected ? _chrome.SwatchRingSelected : _chrome.SwatchRing), StrokeThickness = selected ? 1.5 : 0.5,
                };
                var target = new Border { Width = 13, Height = 13, Child = swatch, Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)) };
                var title = AnnotationColors.Title(rgb);
                ToolTipService.SetToolTip(target, title);
                Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(target, title);
                target.PointerPressed += (_, args) => args.Handled = true;
                target.Tapped += (_, args) =>
                {
                    args.Handled = true;
                    SetAnnotationColor(rgb, custom: false);
                    Refresh();
                };
                swatches.Children.Add(target);
            }
        }
        Refresh();

        // 色盘按钮：彩虹色小圆点。WinUI 没有圆锥渐变，用横向彩虹渐变表示。
        var wheel = new Border
        {
            Width = 13, Height = 13, CornerRadius = new CornerRadius(6.5), Margin = new Thickness(2, 0, 0, 0),
            BorderBrush = Palette.Brush(_chrome.SwatchRing), BorderThickness = new Thickness(0.5),
            Background = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0.5), EndPoint = new Point(1, 0.5),
                GradientStops =
                {
                    new GradientStop { Color = Color.FromArgb(255, 255, 59, 48), Offset = 0 },
                    new GradientStop { Color = Color.FromArgb(255, 255, 214, 10), Offset = 0.25 },
                    new GradientStop { Color = Color.FromArgb(255, 51, 199, 89), Offset = 0.5 },
                    new GradientStop { Color = Color.FromArgb(255, 51, 122, 255), Offset = 0.75 },
                    new GradientStop { Color = Color.FromArgb(255, 186, 102, 250), Offset = 1 },
                },
            },
        };
        ToolTipService.SetToolTip(wheel, L("色盘：自由选择颜色", "Color Wheel: pick any color"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(wheel, L("色盘", "Color Wheel"));
        wheel.PointerPressed += (_, args) => args.Handled = true;
        wheel.Tapped += (_, args) =>
        {
            args.Handled = true;
            ShowColorWheel(wheel, Refresh);
        };

        var chip = _chrome.Chip(_chrome.Text(L("颜色", "Color"), 10, _chrome.LabelColor), swatches, wheel);
        ((StackPanel)chip.Child).Spacing = 3;
        return chip;
    }

    /// <summary>
    /// 色盘弹出框：系统 ColorPicker 的圆环色盘 + 亮度滑块 + 十六进制输入。拖动时停顿 350ms 再生效
    /// （改色会进撤销记录，不能每动一下记一次）；弹出框不关，可以继续选。
    /// </summary>
    private void ShowColorWheel(FrameworkElement anchor, Action refresh)
    {
        if (_closing || anchor.XamlRoot is null || !CommitText()) return;
        var picker = new ColorPicker
        {
            ColorSpectrumShape = ColorSpectrumShape.Ring,
            IsAlphaEnabled = false,
            IsMoreButtonVisible = false,
            IsColorSliderVisible = true,
            IsColorChannelTextInputVisible = false,
            IsHexInputVisible = true,
            IsColorPreviewVisible = true,
            Color = Palette.AnnotationColor(_color),
            Width = 260,
        };
        var pending = (uint?)null;
        UiTimer? debounce = null;
        void Apply()
        {
            debounce?.Stop();
            if (_closing) { pending = null; return; }
            if (pending is not { } rgb) return;
            pending = null;
            SetAnnotationColor(rgb, custom: true);
            refresh();
        }
        debounce = Timer(TimeSpan.FromMilliseconds(350), Apply);
        picker.ColorChanged += (_, args) =>
        {
            pending = (uint)(args.NewColor.R << 16 | args.NewColor.G << 8 | args.NewColor.B);
            debounce.Restart();
        };
        var panel = new StackPanel { Padding = new Thickness(4), RequestedTheme = _palette.ElementTheme };
        ApplySystemControlTheme(panel, _palette);
        panel.Children.Add(picker);
        var flyout = new Flyout { Content = panel, Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Top };
        flyout.Closed += (_, _) =>
        {
            debounce.Dispose(); // 每次打开色盘都新建一个，关掉就退订
            _timers.Remove(debounce);
            if (_closing) return;
            Apply();
        };
        flyout.ShowAt(anchor);
    }

    /// <summary>
    /// 换颜色：正在输入的文字只改草稿；否则立即改点选的标注，没有点选时改最新添加的那条（与 mac 一致）。
    /// 颜色和色盘颜色都记进设置，下次截图沿用。
    /// </summary>
    private void SetAnnotationColor(uint rgb, bool custom)
    {
        if (_composing) return;
        rgb &= 0xFFFFFF;
        _color = rgb;
        if (custom && !AnnotationColors.IsPreset(rgb)) _customColor = rgb;
        if (_text.Visibility == Visibility.Visible)
        {
            _textColor = _color;
            _text.Foreground = Palette.Brush(Palette.AnnotationColor(_color));
            UpdateTextLayout();
        }
        else if (_document.Recolor(_selectedId, _color))
        {
            Redraw();
        }
        try { _settings.Update(settings => settings with { ScreenshotAnnotationColor = _color, ScreenshotCustomColor = _customColor }); }
        catch (Exception error) { Log.Error("保存标注颜色失败", error); }
    }

    private Border NumberChip() => _chrome.ToggleChip(_chrome.Text("①", 11, _numbered ? _palette.Accent : _chrome.LabelColor), L("序号", "Number"), _numbered, value =>
    {
        if (!CommitText()) return;
        _numbered = value;
        SaveAnnotationPreferences();
        BuildOptions();
    }, L("标注序号：文字、矩形、直线、箭头共用一串序号，换工具后接着往下排", "Sequence numbers: shared across text, rectangle, line, and arrow"));

    private Border LineStyleChip()
    {
        var parts = new List<UIElement> { _chrome.Text(L("线型", "Line"), 10, _chrome.LabelColor) };
        var samples = new List<Border>();
        foreach (var (style, title) in new[] { ("solid", L("实线", "Solid")), ("dashed", L("虚线", "Dashed")), ("wavy", L("波浪线", "Wavy")) })
        {
            var line = new Polyline { StrokeThickness = 1.5, StrokeLineJoin = PenLineJoin.Round, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
            if (style == "dashed") line.StrokeDashArray = new DoubleCollection { 1.4, 2 };
            for (var step = 0; step <= 12; step++)
                line.Points.Add(new Point(3 + step, 5 + (style == "wavy" ? Math.Sin(step * Math.PI / 3) * 2 : 0)));
            var sample = new Border { Width = 24, Height = 14, CornerRadius = new CornerRadius(7), Child = new Canvas { Width = 18, Height = 10, Children = { line } } };
            ((Canvas)sample.Child).HorizontalAlignment = HorizontalAlignment.Center;
            ((Canvas)sample.Child).VerticalAlignment = VerticalAlignment.Center;
            ToolTipService.SetToolTip(sample, title);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(sample, title);
            sample.PointerPressed += (_, args) => args.Handled = true;
            sample.Tapped += (_, args) => { args.Handled = true; _lineStyle = style; Paint(); };
            samples.Add(sample);
            parts.Add(sample);
        }
        void Paint()
        {
            string[] styles = ["solid", "dashed", "wavy"];
            for (var index = 0; index < samples.Count; index++)
            {
                var selected = styles[index] == _lineStyle;
                samples[index].Background = Palette.Brush(selected ? _palette.Accent : Color.FromArgb(0, 0, 0, 0));
                ((Polyline)((Canvas)samples[index].Child).Children[0]).Stroke = Palette.Brush(selected ? _palette.AccentForeground : _chrome.LabelColor);
            }
        }
        Paint();
        var chip = _chrome.Chip([.. parts]);
        ((StackPanel)chip.Child).Spacing = 3;
        return chip;
    }

    private void ApplyOutputPreview()
    {
        UpdateSelectionChrome();
        PlaceToolbar();
    }

    private void TogglePicker()
    {
        if (!CommitText()) return;
        _picking = !_picking;
        if (!_picking) { _loupe.Visibility = Visibility.Collapsed; ShowSelection(); }
        RefreshToolButtons();
    }

    private static string PickerTooltip(bool active) => active
        ? L("退出取色（Esc）", "Exit Color Picker (Esc)")
        : L("取色：吸取屏幕像素颜色（单击复制，Shift 切换格式）", "Color Picker: sample screen colors (Click to copy, Shift to switch format)");

    private void RefreshToolButtons()
    {
        foreach (var (tool, button) in _toolButtons) button.Selected = tool == _tool && !_picking;
        _pickButton.Selected = _picking;
        _pickButton.SetTooltip(PickerTooltip(_picking));
        _recordButton.Selected = _recordPanel is not null;
    }

    // ───────────── 选区外观 ─────────────

    private void BuildSelectionChrome()
    {
        _mask = new Microsoft.UI.Xaml.Shapes.Path { Fill = Palette.Brush(Color.FromArgb(128, 0, 0, 0)), IsHitTestVisible = false };
        // 边距那一圈只压暗一点（mac 在遮罩上按 0.55 挖开），让人看出导出图会多出这一圈。
        _paddingRing = new Microsoft.UI.Xaml.Shapes.Path { Fill = Palette.Brush(Color.FromArgb(58, 0, 0, 0)), IsHitTestVisible = false };
        _paddingOutline = new Rectangle
        {
            Stroke = Palette.Brush(Color.FromArgb(89, 255, 255, 255)), StrokeThickness = 1,
            StrokeDashArray = new DoubleCollection { 5, 4 }, IsHitTestVisible = false,
        };
        _overlay.Children.Add(_mask);
        _overlay.Children.Add(_paddingRing);
        _overlay.Children.Add(_paddingOutline);
        for (var index = 0; index < 8; index++)
        {
            var handle = new Ellipse { Width = 7, Height = 7, Fill = Palette.Brush(Color.FromArgb(255, 255, 255, 255)), Stroke = Palette.Brush(_palette.Accent), StrokeThickness = 1.5, IsHitTestVisible = false, Visibility = Visibility.Collapsed };
            _handles.Add(handle);
        }
        _sizeText = _chrome.Text("", 11, _chrome.LabelColor);
        _sizeText.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        _sizeLabel = new Border
        {
            Padding = new Thickness(8, 3, 8, 3), CornerRadius = new CornerRadius(10),
            Background = Palette.Brush(Palette.Alpha(_chrome.PanelFill, 0.92)), Child = _sizeText, IsHitTestVisible = false,
            Visibility = Visibility.Collapsed,
        };
        // 尺寸标签量好大小后只需要重新摆位，不必整套重算遮罩。
        _sizeLabel.SizeChanged += (_, _) => PlaceSizeLabel();
    }

    /// <summary>选区上下的装饰都放在选区边框之后加入，保证盖在标注上面。</summary>
    private void AddSelectionDecorations()
    {
        foreach (var handle in _handles) _overlay.Children.Add(handle);
        _overlay.Children.Add(_sizeLabel);
    }

    private double PreviewPadding => _imageMode || !_locked ? 0 : Math.Max(0, _outputPadding);

    private double PreviewRadius(Rect content) => _imageMode || !_locked ? 0
        : Math.Min(Math.Max(0, _outputRadius), Math.Min(content.Width, content.Height) / 2);

    /// <summary>
    /// 遮罩、边距预览、选区边框、拖拽圆点和尺寸标签，跟着选区和输出样式一起更新。
    /// 悬停形变时每帧都会调用：遮罩几何原地改顶点，隐藏的拖拽圆点不碰，尺寸文字没变就不重写。
    /// </summary>
    private void UpdateSelectionChrome()
    {
        if (_mask is null) return;
        var full = new Rect(0, 0, Math.Max(1, _overlay.ActualWidth > 0 ? _overlay.ActualWidth : _frame.Width / Scale), Math.Max(1, _overlay.ActualHeight > 0 ? _overlay.ActualHeight : _frame.Height / Scale));
        if (_imageMode)
        {
            _mask.Visibility = _paddingRing.Visibility = _paddingOutline.Visibility = _sizeLabel.Visibility = Visibility.Collapsed;
            foreach (var handle in _handles) handle.Visibility = Visibility.Collapsed;
            _handlesShown = false;
            return;
        }
        var morphing = !_locked && _morphSample is not null;
        var visible = morphing || _region.IsValid;
        var content = morphing
            ? new Rect(_morphSample!.Value.X, _morphSample.Value.Y, _morphSample.Value.Width, _morphSample.Value.Height)
            : (visible ? new Rect(_region.X / Scale, _region.Y / Scale, _region.Width / Scale, _region.Height / Scale) : new Rect(0, 0, 0, 0));
        var radius = morphing ? _morphSample!.Value.CornerRadius : PreviewRadius(content);
        var padding = visible ? PreviewPadding : 0;
        var outer = new Rect(content.X - padding, content.Y - padding, content.Width + 2 * padding, content.Height + 2 * padding);
        var outerRadius = radius + padding * 0.15;
        if (_maskGeometry.Update(full, 0, visible ? outer : content, outerRadius)) _mask.Data = _maskGeometry.Current;
        _mask.Visibility = Visibility.Visible;
        var showPadding = padding > 0.5;
        var paddingVisibility = showPadding ? Visibility.Visible : Visibility.Collapsed;
        if (_paddingRing.Visibility != paddingVisibility) _paddingRing.Visibility = _paddingOutline.Visibility = paddingVisibility;
        if (showPadding)
        {
            if (_paddingGeometry.Update(outer, outerRadius, content, radius)) _paddingRing.Data = _paddingGeometry.Current;
            Canvas.SetLeft(_paddingOutline, outer.X); Canvas.SetTop(_paddingOutline, outer.Y);
            _paddingOutline.Width = outer.Width; _paddingOutline.Height = outer.Height;
            _paddingOutline.RadiusX = _paddingOutline.RadiusY = outerRadius;
        }
        _selection.RadiusX = _selection.RadiusY = radius;
        _selection.StrokeThickness = _locked ? 1.5 : 2;

        var showHandles = visible && _locked;
        if (showHandles)
        {
            var centerX = content.Left + content.Width / 2;
            var centerY = content.Top + content.Height / 2;
            PlaceHandle(0, content.Left, content.Top); PlaceHandle(1, centerX, content.Top); PlaceHandle(2, content.Right, content.Top);
            PlaceHandle(3, content.Right, centerY); PlaceHandle(4, content.Right, content.Bottom);
            PlaceHandle(5, centerX, content.Bottom); PlaceHandle(6, content.Left, content.Bottom); PlaceHandle(7, content.Left, centerY);
        }
        if (showHandles != _handlesShown)
        {
            _handlesShown = showHandles;
            foreach (var handle in _handles) handle.Visibility = showHandles ? Visibility.Visible : Visibility.Collapsed;
        }

        var labelVisibility = visible ? Visibility.Visible : Visibility.Collapsed;
        if (_sizeLabel.Visibility != labelVisibility) _sizeLabel.Visibility = labelVisibility;
        if (visible)
        {
            var hint = !_locked && _scrollHintVisible && _hoverHierarchy.Count > 0 && _hoverHierarchy.Current is not null;
            var key = (_region.Width, _region.Height,
                hint ? _hoverHierarchy.SelectedIndex : -1, hint ? _hoverHierarchy.Count : -1,
                hint ? _hoverHierarchy.Current!.Value.Kind : default, hint);
            if (key != _sizeTextKey)
            {
                _sizeTextKey = key;
                _sizeText.Text = hint
                    ? $"{_region.Width} × {_region.Height} · {CaptureElementPolicy.KindDisplayName(key.Item5)} {key.Item3 + 1}/{key.Item4}"
                    : $"{_region.Width} × {_region.Height}";
            }
            _sizeLabelAnchor = content;
            _sizeLabelPadding = padding;
            PlaceSizeLabel();
        }
    }

    private void PlaceHandle(int index, double x, double y)
    {
        Canvas.SetLeft(_handles[index], x - 3.5);
        Canvas.SetTop(_handles[index], y - 3.5);
    }

    private void PlaceSizeLabel()
    {
        if (_sizeLabel is null || _sizeLabel.Visibility != Visibility.Visible) return;
        var content = _sizeLabelAnchor;
        Canvas.SetLeft(_sizeLabel, content.X + content.Width / 2 - _sizeLabel.ActualWidth / 2);
        Canvas.SetTop(_sizeLabel, Math.Max(14, content.Top - _sizeLabelPadding - 16) - _sizeLabel.ActualHeight / 2);
    }
}
