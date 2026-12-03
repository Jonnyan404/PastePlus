using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 独立置顶钉图，支持拖动、滚轮缩放、双击原始尺寸及复制保存。
/// 窗口是一块盖住所在屏幕工作区的透明宿主，图片在里面移动和缩放，窗口区域只留图片及阴影那一块（区域外的点击落到下层窗口）。
/// 以前每一格缩放都要改窗口大小：WinUI 内容和窗口区域都比窗口晚一帧跟上，图片会先被裁、再错位一下，看起来一直在抖。
/// </summary>
internal sealed class PinWindow : Window
{
    private readonly Grid _root = new();
    private readonly Grid _frame = new() { HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
    private readonly Grid _contentBox = new() { Margin = new Thickness(PinShadow.ShadowPad), Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)) };
    private readonly ShadowLayer _normalShadow;
    private readonly ShadowLayer _elevatedShadow;
    private readonly Border _hoverBorder;
    private readonly Border _closeButton;
    private readonly FrameworkElement _view;
    private readonly double _cornerRadius;
    private readonly Func<byte[], Task> _copy;
    private readonly Action<string> _notice;
    private readonly int _width;
    private readonly int _height;
    private byte[]? _png;
    private bool _working;
    private bool _hovering;
    private double _zoom = 1;
    private (int X, int Y)? _dragStart;
    private (double X, double Y) _dragCenter;
    /// <summary>钉图中心（屏幕物理像素，浮点）。缩放围绕它进行，与 mac 一样；不从取整后的位置反推，避免逐步漂移。</summary>
    private double _centerX;
    private double _centerY;
    private double _targetZoom = 1;
    private readonly UiTimer _zoomTimer;
    /// <summary>宿主窗口客户区（屏幕物理像素），等于钉图所在屏幕的工作区。</summary>
    private RectInt32 _host;
    /// <summary>图片含主题色阴影外框当前所在的矩形（相对宿主客户区，物理像素）。</summary>
    private RectInt32 _shown;
    private readonly UiTimer _regionTimer;
    private readonly PastePlus.App.Services.LiveObjects.Token _live = PastePlus.App.Services.LiveObjects.Track("钉图");
    private nint Hwnd => Win32Interop.GetWindowFromWindowId(AppWindow.Id);

    private PinWindow(FrameworkElement content, int width, int height, Palette palette, Func<byte[], Task> copy, Action<string> notice, byte[]? png = null, double cornerRadius = 0)
    {
        _width = width;
        _height = height;
        _cornerRadius = double.IsFinite(cornerRadius) && cornerRadius > 0 ? cornerRadius : 0;
        _copy = copy;
        _notice = notice;
        _png = png;
        _root.RequestedTheme = palette.ElementTheme;
        ApplySystemControlTheme(_root, palette);
        _frame.Background = null;
        _view = content is Image ? content : new Viewbox { Child = content, Stretch = Stretch.Fill };

        _hoverBorder = new Border
        {
            BorderBrush = Palette.Brush(palette.Accent),
            BorderThickness = new Thickness(2),
            CornerRadius = new CornerRadius(_cornerRadius > 0 ? _cornerRadius : 3),
            IsHitTestVisible = false,
            Visibility = Visibility.Collapsed,
        };

        _closeButton = new Border
        {
            Width = 20,
            Height = 20,
            CornerRadius = new CornerRadius(10),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 4, 4, 0),
            Background = Palette.Brush(Color.FromArgb(158, 0, 0, 0)),
            BorderBrush = Palette.Brush(Color.FromArgb(64, 255, 255, 255)),
            BorderThickness = new Thickness(1),
            Child = Glyph(Icons.Close, 8, Color.FromArgb(255, 255, 255, 255)),
            Visibility = Visibility.Collapsed,
        };
        ToolTipService.SetToolTip(_closeButton, L("关闭钉图（Esc）", "Close Pin (Esc)"));
        AutomationProperties.SetName(_closeButton, L("关闭", "Close"));
        _closeButton.PointerPressed += (_, args) =>
        {
            args.Handled = true;
            Close();
        };

        Title = L("PastePlus 钉图", "PastePlus Pin");
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = false;
        presenter.IsAlwaysOnTop = true;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        // 透明分层窗口 + 裁掉 WinUI 留下的 3px 细框，钉图边缘不再有一圈白边。
        FloatingWindow.Prepare(this);

        // 在 FloatingWindow（TransparentBackdrop）里绝不使用 LayerVisual / DropShadow，改用 8 切片预乘 BGRA8 主题色高斯阴影。
        var tileScale = Math.Clamp(WindowHelper.ScaleFor(Hwnd), 1.0, 2.0);
        var accentRgb = (uint)(palette.Accent.R << 16 | palette.Accent.G << 8 | palette.Accent.B);
        _normalShadow = ShadowLayer.Build(PinShadow.RenderSlices(accentRgb, _cornerRadius, tileScale, elevated: false), tileScale);
        _elevatedShadow = ShadowLayer.Build(PinShadow.RenderSlices(accentRgb, _cornerRadius, tileScale, elevated: true), tileScale);
        _elevatedShadow.Grid.Visibility = Visibility.Collapsed;

        _contentBox.Children.Add(_view);
        _contentBox.Children.Add(_hoverBorder);
        _contentBox.Children.Add(_closeButton);
        _frame.Children.Add(_normalShadow.Grid);
        _frame.Children.Add(_elevatedShadow.Grid);
        _frame.Children.Add(_contentBox);
        _root.Children.Add(_frame);
        Content = _root;

        // 触控板一次滚动会连发很多滚轮事件：累计到目标倍率，每帧最多改一次窗口大小。
        _zoomTimer = new UiTimer(DispatcherQueue, TimeSpan.FromMilliseconds(16), () => ApplyZoom(_targetZoom));
        // 内容比窗口区域晚一帧更新：移动 / 缩放时区域先取新旧两块的并集，等内容画好再收回到图片与阴影大小。
        _regionTimer = new UiTimer(DispatcherQueue, TimeSpan.FromMilliseconds(80), () => SetRegion(_shown));
        // 关掉后立即放掉图片、阴影贴片和 PNG，并退订计时器，窗口才能被回收（见 UiTimer、WindowEvents）。
        this.WhenClosed(() =>
        {
            _zoomTimer.Dispose();
            _regionTimer.Dispose();
            if (_view is Image image) image.Source = null;
            else if (_view is Viewbox viewbox) viewbox.Child = null;
            _normalShadow.Clear();
            _elevatedShadow.Clear();
            _contentBox.Children.Clear();
            _frame.Children.Clear();
            _png = null;
        });

        _contentBox.PointerEntered += (_, _) => { _hovering = true; UpdateInteractionVisuals(); };
        _contentBox.PointerExited += (_, _) => { _hovering = false; UpdateInteractionVisuals(); };
        _contentBox.PointerPressed += (_, args) =>
        {
            if (!args.GetCurrentPoint(_contentBox).Properties.IsLeftButtonPressed) return;
            _dragStart = WindowHelper.CursorPosition();
            _dragCenter = (_centerX, _centerY);
            _contentBox.CapturePointer(args.Pointer);
            UpdateInteractionVisuals();
        };
        _contentBox.PointerMoved += (_, _) =>
        {
            if (_dragStart is not { } start) return;
            var cursor = WindowHelper.CursorPosition();
            _centerX = _dragCenter.X + cursor.X - start.X;
            _centerY = _dragCenter.Y + cursor.Y - start.Y;
            Layout();
        };
        _contentBox.PointerReleased += (_, args) => { EndDrag(); _contentBox.ReleasePointerCapture(args.Pointer); };
        _contentBox.PointerCaptureLost += (_, _) => EndDrag();
        _contentBox.PointerWheelChanged += (_, args) =>
        {
            // mac：exp(delta × 0.012)；滚轮一格（120）放大约 10%。
            var delta = args.GetCurrentPoint(_contentBox).Properties.MouseWheelDelta;
            _targetZoom = Math.Clamp(_targetZoom * Math.Exp(delta / 120.0 * Math.Log(1.1)), MinimumZoom, MaximumZoom);
            if (!_zoomTimer.IsRunning) _zoomTimer.Start();
            args.Handled = true;
        };
        _contentBox.DoubleTapped += (_, args) => { ApplyZoom(1); args.Handled = true; };
        var menu = new MenuFlyout();
        AddMenu(L("复制（Ctrl+C）", "Copy (Ctrl+C)"), Icons.Copy, () => _ = ActAsync(save: false));
        AddMenu(L("保存 PNG（Ctrl+S）", "Save PNG (Ctrl+S)"), Icons.Download, () => _ = ActAsync(save: true));
        AddMenu(L("恢复原始尺寸", "Actual Size"), Icons.Image, () => ApplyZoom(1));
        menu.Items.Add(new MenuFlyoutSeparator());
        AddMenu(L("关闭钉图（Esc）", "Close Pin (Esc)"), Icons.Close, Close);
        _contentBox.ContextFlyout = menu;
        _root.PreviewKeyDown += async (_, args) =>
        {
            var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            if (args.Key == VirtualKey.Escape) { Close(); args.Handled = true; }
            else if (ctrl && args.Key is VirtualKey.C or VirtualKey.S) { args.Handled = true; await ActAsync(args.Key == VirtualKey.S); }
        };

        void AddMenu(string title, string glyph, Action action)
        {
            var item = new MenuFlyoutItem { Text = title, Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
    }

    public static async Task<PinWindow> FromImageAsync(byte[] png, Palette palette, Func<byte[], Task> copy, Action<string> notice, double cornerRadius = 0)
    {
        if (!PngInfo.TryReadSize(png, out var width, out var height)) throw new InvalidDataException(L("无法读取钉图尺寸", "Unable to read pin image size"));
        var image = new Image { Source = await ImageRendering.LoadAsync(png), Stretch = Stretch.Fill };
        return new PinWindow(image, width, height, palette, copy, notice, png, cornerRadius);
    }

    /// <summary>文本与链接按 mac 的 340 内容宽、18/14 内边距渲染为卡片。</summary>
    public static PinWindow FromText(string text, Palette palette, Func<byte[], Task> copy, Action<string> notice)
    {
        var label = new TextBlock
        {
            Text = text.Trim(), FontSize = 14, FontWeight = FontWeights.Medium,
            Foreground = Palette.Brush(palette.TextPrimary), TextWrapping = TextWrapping.Wrap, Width = 340, MaxHeight = 2000,
        };
        label.Measure(new Windows.Foundation.Size(340, 2000));
        var height = Math.Max(48, (int)Math.Ceiling(label.DesiredSize.Height) + 28);
        var background = palette.SupportsTranslucency
            ? Color.FromArgb((byte)Math.Round(ThemeSurfaceOpacity.Alpha(0.84, palette.SurfaceSolidity) * 255), 255, 255, 255)
            : palette.BgElevated;
        var card = new Border
        {
            Width = 376, Height = height, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(palette.CardCorner),
            Background = Palette.Brush(background), BorderBrush = Palette.Brush(palette.Border), BorderThickness = new Thickness(1), Child = label,
        };
        return new PinWindow(card, 752, height * 2, palette, copy, notice, cornerRadius: palette.CardCorner);
    }

    /// <summary>
    /// <paramref name="originalSize"/>：截图和图片记录按原始像素（100%）显示，超出工作区仍保留原始尺寸，可拖动或滚轮缩放；
    /// 文本 / 链接卡片与 mac 一样限制在 520×720 以内。
    /// </summary>
    public void Present(bool originalSize = false)
    {
        var (cursorX, cursorY) = WindowHelper.CursorPosition();
        var area = DisplayArea.GetFromPoint(new PointInt32(cursorX, cursorY), DisplayAreaFallback.Nearest).WorkArea;
        Host(area);
        var scale = Math.Max(0.5, WindowHelper.ScaleFor(Hwnd));
        var fit = PinLayout.InitialZoom(_width, _height, area.Width, area.Height, scale, originalSize);
        var width = _width * fit;
        var height = _height * fit;
        _centerX = Math.Clamp(cursorX, area.X + width / 2, Math.Max(area.X + width / 2, area.X + area.Width - width / 2));
        _centerY = Math.Clamp(cursorY, area.Y + height / 2, Math.Max(area.Y + height / 2, area.Y + area.Height - height / 2));
        ApplyZoom(fit);
        AppWindow.Show();
        // WinUI 显示时会把细框加回来：再摆一次，让客户区正好是工作区。
        Host(area);
        Layout(exact: true);
        Activate();
        _root.IsTabStop = true;
        _root.Focus(FocusState.Programmatic);
    }

    private const double MinimumZoom = 0.1;
    private const double MaximumZoom = 5;

    private void UpdateInteractionVisuals()
    {
        var dragging = _dragStart is not null;
        var elevated = _hovering || dragging;
        _hoverBorder.Visibility = elevated ? Visibility.Visible : Visibility.Collapsed;
        _normalShadow.Grid.Visibility = elevated ? Visibility.Collapsed : Visibility.Visible;
        _elevatedShadow.Grid.Visibility = elevated ? Visibility.Visible : Visibility.Collapsed;
        _closeButton.Visibility = _hovering && !dragging ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ApplyZoom(double zoom)
    {
        _zoomTimer.Stop();
        _zoom = _targetZoom = Math.Clamp(zoom, MinimumZoom, MaximumZoom);
        Layout();
    }

    /// <summary>
    /// 按中心和倍率摆放图片，中心保持不动；至少留 40 像素在屏幕内（mac clampPinOrigin）。
    /// 中心移到另一块屏幕时，宿主窗口跟着换到那块屏幕的工作区。
    /// </summary>
    private void Layout(bool exact = false)
    {
        var area = DisplayArea.GetFromPoint(new PointInt32((int)_centerX, (int)_centerY), DisplayAreaFallback.Nearest).WorkArea;
        if (!area.Equals(_host)) { Host(area); exact = true; }
        var width = Math.Max(16, (int)Math.Round(_width * _zoom));
        var height = Math.Max(16, (int)Math.Round(_height * _zoom));
        var x = (int)Math.Round(_centerX - width / 2.0);
        var y = (int)Math.Round(_centerY - height / 2.0);
        const int visible = 40;
        x = Math.Clamp(x, area.X + visible - width, area.X + area.Width - visible);
        y = Math.Clamp(y, area.Y + visible - height, area.Y + area.Height - visible);
        var scale = Math.Max(0.5, WindowHelper.ScaleFor(Hwnd));
        var padPx = (int)Math.Ceiling(PinShadow.ShadowPad * scale);
        var previous = _shown;
        _shown = new RectInt32(x - _host.X - padPx, y - _host.Y - padPx, width + padPx * 2, height + padPx * 2);
        var imgWidthDip = width / scale;
        var imgHeightDip = height / scale;
        var frameWidth = imgWidthDip + PinShadow.ShadowPad * 2;
        var frameHeight = imgHeightDip + PinShadow.ShadowPad * 2;
        _frame.Margin = new Thickness(_shown.X / scale, _shown.Y / scale, 0, 0);
        _frame.Width = frameWidth;
        _frame.Height = frameHeight;
        _normalShadow.UpdateSize(frameWidth, frameHeight);
        _elevatedShadow.UpdateSize(frameWidth, frameHeight);
        var borderCorner = _cornerRadius > 0
            ? PinShadow.ClampCornerRadius(_cornerRadius, imgWidthDip, imgHeightDip)
            : Math.Min(3.0, Math.Min(imgWidthDip, imgHeightDip) * 0.5);
        _hoverBorder.CornerRadius = new CornerRadius(borderCorner);
        if (exact || previous.Width == 0) { _regionTimer.Stop(); SetRegion(_shown); return; }
        var left = Math.Min(previous.X, _shown.X);
        var top = Math.Min(previous.Y, _shown.Y);
        SetRegion(new RectInt32(left, top, Math.Max(previous.X + previous.Width, _shown.X + _shown.Width) - left, Math.Max(previous.Y + previous.Height, _shown.Y + _shown.Height) - top));
        _regionTimer.Stop();
        _regionTimer.Start();
    }

    /// <summary>窗口客户区正好盖住 area（工作区）；WinUI 留下的细框落在外面，被窗口区域裁掉。</summary>
    private void Host(RectInt32 area)
    {
        _host = area;
        var outer = WindowHelper.OuterRectForClient(Hwnd, area.X, area.Y, area.Width, area.Height);
        AppWindow.MoveAndResize(new RectInt32(outer.X, outer.Y, outer.Width, outer.Height));
        // 换到 DPI 不同的屏幕时系统可能按新 DPI 改过窗口大小：客户区不对就再摆一次。
        var (_, _, width, height) = WindowHelper.ClientRectInWindow(Hwnd);
        if (width == area.Width && height == area.Height) return;
        outer = WindowHelper.OuterRectForClient(Hwnd, area.X, area.Y, area.Width, area.Height);
        AppWindow.MoveAndResize(new RectInt32(outer.X, outer.Y, outer.Width, outer.Height));
    }

    /// <summary>只有图片及阴影这块接收鼠标、参与绘制；rect 相对客户区。</summary>
    private void SetRegion(RectInt32 rect)
    {
        var (clientX, clientY, _, _) = WindowHelper.ClientRectInWindow(Hwnd);
        TransparentWindow.SetHitRegion(Hwnd, [(clientX + rect.X, clientY + rect.Y, rect.Width, rect.Height)]);
    }

    private void EndDrag()
    {
        if (_dragStart is null) return;
        _dragStart = null;
        // 拖到边上被夹住时，以图片实际所在位置为新的缩放中心（_shown 四周对称扩了 padPx，中心不变）。
        _centerX = _host.X + _shown.X + _shown.Width / 2.0;
        _centerY = _host.Y + _shown.Y + _shown.Height / 2.0;
        UpdateInteractionVisuals();
        Layout(exact: true);
    }

    private async Task ActAsync(bool save)
    {
        if (_working) return;
        _working = true;
        try
        {
            _png ??= await ImageRendering.PngAsync(_view, _width, _height);
            if (save) { if (await ImageRendering.SaveAsAsync(_png, Hwnd)) _notice(L("钉图已保存。", "Pin saved.")); }
            else await _copy(_png);
        }
        catch (Exception error) { Log.Error("导出钉图失败", error); _notice(L("无法导出钉图，请检查剪贴板和下载目录。", "Unable to export pin. Check the clipboard and downloads folder.")); }
        finally { _working = false; }
    }

    private sealed class ShadowLayer
    {
        public Grid Grid { get; }
        private readonly ColumnDefinition _left;
        private readonly ColumnDefinition _right;
        private readonly RowDefinition _top;
        private readonly RowDefinition _bottom;
        private readonly double _sideDip;
        private readonly double _topDip;
        private readonly double _bottomDip;
        private readonly Image[] _tiles;

        private ShadowLayer(
            Grid grid,
            ColumnDefinition left,
            ColumnDefinition right,
            RowDefinition top,
            RowDefinition bottom,
            double sideDip,
            double topDip,
            double bottomDip,
            Image[] tiles)
        {
            Grid = grid;
            _left = left;
            _right = right;
            _top = top;
            _bottom = bottom;
            _sideDip = sideDip;
            _topDip = topDip;
            _bottomDip = bottomDip;
            _tiles = tiles;
        }

        public static ShadowLayer Build(PinShadowSlices slices, double tileScale)
        {
            var sideDip = slices.SideSlicePx / tileScale;
            var topDip = slices.TopSlicePx / tileScale;
            var bottomDip = slices.BottomSlicePx / tileScale;
            var grid = new Grid { IsHitTestVisible = false };
            var left = new ColumnDefinition { Width = new GridLength(sideDip) };
            var right = new ColumnDefinition { Width = new GridLength(sideDip) };
            var top = new RowDefinition { Height = new GridLength(topDip) };
            var bottom = new RowDefinition { Height = new GridLength(bottomDip) };
            grid.ColumnDefinitions.Add(left);
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(right);
            grid.RowDefinitions.Add(top);
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(bottom);

            var tiles = new Image[8];
            tiles[0] = Place(grid, slices.TopLeft, 0, 0);
            tiles[1] = Place(grid, slices.Top, 0, 1);
            tiles[2] = Place(grid, slices.TopRight, 0, 2);
            tiles[3] = Place(grid, slices.Left, 1, 0);
            tiles[4] = Place(grid, slices.Right, 1, 2);
            tiles[5] = Place(grid, slices.BottomLeft, 2, 0);
            tiles[6] = Place(grid, slices.Bottom, 2, 1);
            tiles[7] = Place(grid, slices.BottomRight, 2, 2);

            return new ShadowLayer(grid, left, right, top, bottom, sideDip, topDip, bottomDip, tiles);
        }

        public void UpdateSize(double frameWidth, double frameHeight)
        {
            var side = frameWidth < _sideDip * 2 ? Math.Max(0, frameWidth * 0.5) : _sideDip;
            double top, bottom;
            var verticalSum = _topDip + _bottomDip;
            if (frameHeight < verticalSum && verticalSum > 0)
            {
                top = Math.Max(0, frameHeight * (_topDip / verticalSum));
                bottom = Math.Max(0, frameHeight - top);
            }
            else
            {
                top = _topDip;
                bottom = _bottomDip;
            }
            _left.Width = new GridLength(side);
            _right.Width = new GridLength(side);
            _top.Height = new GridLength(top);
            _bottom.Height = new GridLength(bottom);
        }

        public void Clear()
        {
            foreach (var tile in _tiles) tile.Source = null;
            Grid.Children.Clear();
        }

        private static Image Place(Grid grid, PinShadowTile tile, int row, int column)
        {
            var bitmap = new WriteableBitmap(tile.Width, tile.Height);
            using (var stream = bitmap.PixelBuffer.AsStream())
            {
                stream.Write(tile.Pixels, 0, tile.Pixels.Length);
            }
            bitmap.Invalidate();
            var image = new Image { Source = bitmap, Stretch = Stretch.Fill, IsHitTestVisible = false };
            Grid.SetRow(image, row);
            Grid.SetColumn(image, column);
            grid.Children.Add(image);
            return image;
        }
    }
}
