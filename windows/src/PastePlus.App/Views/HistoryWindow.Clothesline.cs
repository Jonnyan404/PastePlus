using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Models;
using PastePlus.Core.Platform;
using PastePlus.Core.Presentation;
using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Streams;
using Windows.UI;
using static PastePlus.App.Views.PanelControls;
using L = PastePlus.Core.Presentation.ClotheslineLayout;

namespace PastePlus.App.Views;

/// <summary>
/// 晾衣架形态（mac 版 ClotheslineHistoryPanelView）：背景完全透明，一根横杆贯穿屏幕，每条记录是夹在杆上的一张卡片。
/// 顶部悬浮一条工具条，平时收成一个小胶囊，鼠标移上去展开。
/// 只有工具条、横杆区和提示条接收鼠标，其余透明区域的点击直接落到下层应用；
/// 用户点穿进某个应用后，那个应用就是之后的粘贴目标。卡片可以拖到其他应用里。
/// </summary>
public sealed partial class HistoryWindow
{
    private static readonly TimeSpan ToolbarCollapseDelay = TimeSpan.FromSeconds(1.5);
    /// <summary>每次呼出后这段时间内创建的卡片播放入场摆动。</summary>
    private static readonly TimeSpan IntroDuration = TimeSpan.FromSeconds(0.9);

    private readonly bool _clothesline;
    private readonly UiTimer _collapseTimer;
    /// <summary>仅在晾衣架可见时跟踪前台，点穿后连续切换应用也能更新粘贴目标。</summary>
    private readonly bool _animations = new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
    private readonly List<ClotheslineSlot> _slots = [];
    private readonly Dictionary<Guid, ClotheslineSlot> _slotCache = [];
    private Grid? _toolbarHost;
    private Border? _toolbarCollapsed;
    private Border? _toolbarExpanded;
    private TextBlock? _collapsedCount;
    private StackPanel? _collapsedFilterHost;
    private bool _pointerOverToolbar;
    private bool _searchFocused;
    private DateTimeOffset _introUntil;
    /// <summary>面板呼出后用户最后点进的外部窗口；为空时用呼出前的前台窗口。</summary>
    private WindowHandle _recentTarget;
    private ClotheslineDropPolicy.SessionTracker _dragSession;
    private bool IsDragging => _dragSession.IsActive;
    private ClotheslineSlot? _liftedSlot;
    /// <summary>拖拽结束后立即卸载的 Esc 监听，不拦截用户按键。</summary>
    private DragCancellationMonitor? _dragCancellation;
    private (int X, int Y) _dragOrigin;

    private WindowHandle PasteTargetWindow => _clothesline && !_recentTarget.IsEmpty ? _recentTarget : _target;

    // ───────────── 界面 ─────────────

    private void BuildClotheslineChrome()
    {
        _root.Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)); // 真透明，透出下层应用
        _body = _root; // 空状态和提示条直接放在整个面板上
        _root.Children.Add(BuildRail());
        _root.Children.Add(BuildFloatingToolbar());
    }

    /// <summary>横杆区：一根金属横杆贯穿屏幕，两端圆头，卡片一格一格挂在杆下，可以横向滚动。</summary>
    private ScrollViewer BuildRail()
    {
        _list = new StackPanel { Orientation = Orientation.Horizontal, Padding = new Thickness(L.EdgePadding, 0, L.EdgePadding, 0) };
        var content = new Grid { Height = L.RailHeight };
        content.Children.Add(Rod());
        content.Children.Add(Finial(HorizontalAlignment.Left));
        content.Children.Add(Finial(HorizontalAlignment.Right));
        content.Children.Add(_list);

        _scroller = new ScrollViewer
        {
            Content = content,
            Height = L.RailHeight,
            Margin = new Thickness(0, L.ToolbarZoneHeight, 0, 0),
            VerticalAlignment = VerticalAlignment.Top,
            HorizontalScrollMode = ScrollMode.Enabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollMode = ScrollMode.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            IsTabStop = true,
            UseSystemFocusVisuals = false,
        };
        // 卡片少时横杆也铺满整个屏幕宽度，右端圆头停在屏幕边上。
        _scroller.SizeChanged += (_, e) => content.MinWidth = e.NewSize.Width;
        _scroller.ViewChanged += (_, _) => LoadMoreIfNeeded();
        ScrollHorizontallyWithWheel(_scroller);
        return _scroller;
    }

    /// <summary>横杆：顶部高光、底部压暗的金属渐变，下方投一道细长阴影。</summary>
    private static StackPanel Rod()
    {
        var metal = new Grid
        {
            Height = L.RodThickness,
            Background = new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0),
                EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops =
                {
                    new GradientStop { Color = Gray(0.97), Offset = 0 },
                    new GradientStop { Color = Gray(0.80), Offset = 0.5 },
                    new GradientStop { Color = Gray(0.56), Offset = 1 },
                },
            },
        };
        metal.Children.Add(new Rectangle { Height = 0.5, VerticalAlignment = VerticalAlignment.Top, Fill = Palette.Brush(Color.FromArgb(217, 255, 255, 255)) });
        metal.Children.Add(new Rectangle { Height = 0.5, VerticalAlignment = VerticalAlignment.Bottom, Fill = Palette.Brush(Color.FromArgb(71, 0, 0, 0)) });
        var shadow = new Rectangle
        {
            Height = 8,
            Fill = new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0),
                EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops =
                {
                    new GradientStop { Color = Color.FromArgb(51, 0, 0, 0), Offset = 0 },
                    new GradientStop { Color = Color.FromArgb(0, 0, 0, 0), Offset = 1 },
                },
            },
        };
        var rod = new StackPanel { Margin = new Thickness(0, L.RodInset, 0, 0), VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
        rod.Children.Add(metal);
        rod.Children.Add(shadow);
        return rod;
    }

    /// <summary>横杆两端的圆头，告诉用户列表从哪里开始、到哪里结束。</summary>
    private static Ellipse Finial(HorizontalAlignment side) => new()
    {
        Width = 14,
        Height = 14,
        HorizontalAlignment = side,
        VerticalAlignment = VerticalAlignment.Top,
        Margin = new Thickness(side == HorizontalAlignment.Left ? 4 : 0, L.RodInset + L.RodThickness / 2 - 7, side == HorizontalAlignment.Right ? 4 : 0, 0),
        Fill = new RadialGradientBrush
        {
            Center = new Windows.Foundation.Point(0.35, 0.3),
            GradientOrigin = new Windows.Foundation.Point(0.35, 0.3),
            RadiusX = 9.0 / 14,
            RadiusY = 9.0 / 14,
            GradientStops =
            {
                new GradientStop { Color = Gray(0.98), Offset = 0 },
                new GradientStop { Color = Gray(0.60), Offset = 1 },
            },
        },
        Stroke = Palette.Brush(Color.FromArgb(64, 0, 0, 0)),
        StrokeThickness = 0.5,
        IsHitTestVisible = false,
    };

    /// <summary>
    /// 居中悬浮在横杆上方的工具条：收起时是“🔍 N 条”的小胶囊，鼠标移上去展开成完整工具条，
    /// 移开 1.5 秒后自动收起；搜索框里有内容或正在输入时保持展开。
    /// </summary>
    private Grid BuildFloatingToolbar()
    {
        _collapsedCount = Label("", 11, _palette.TextSecondary, FontWeights.SemiBold);
        _collapsedCount.VerticalAlignment = VerticalAlignment.Center;
        _collapsedFilterHost = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        _collapsedCollectingHost = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        var handle = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        handle.Children.Add(Glyph(Icons.Search, 11, _palette.TextSecondary));
        handle.Children.Add(_collapsedFilterHost);
        handle.Children.Add(_collapsedCount);
        handle.Children.Add(_collapsedCollectingHost);
        UpdateCollapsedFilterChip();
        _toolbarCollapsed = ToolbarSurface(handle, new Thickness(14, 0, 14, 0), 14);
        _toolbarCollapsed.Height = 28;
        _toolbarCollapsed.Tapped += (_, _) => ExpandToolbar();
        ToolTipService.SetToolTip(_toolbarCollapsed, L("展开历史面板工具栏", "Expand History Toolbar"));
        AutomationProperties.SetName(_toolbarCollapsed, L("展开历史面板工具栏", "Expand History Toolbar"));

        _searchPill = BuildSearch(180);
        _collectingHost = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        var (countChip, count) = StatusChip(_palette, Icons.History);
        _count = count;
        _folderToolbarButton = IconButton(_palette, Icons.Folder, L("收藏到收藏夹（Ctrl+G 新建收藏夹）", "Add to Folder (Ctrl+G for New Folder)"), () => ShowToolbarFolderMenu(_folderToolbarButton));
        AutomationProperties.SetName(_folderToolbarButton, L("收藏到收藏夹", "Add to Folder"));
        _multiSelectToolbarButton = IconButton(_palette, Icons.MultiSelect, L("多选（Ctrl 或 Shift 点击卡片也可以）", "Multi-Select (or Ctrl/Shift-click cards)"), EnterMultiSelect);
        AutomationProperties.SetName(_multiSelectToolbarButton, L("多选", "Multi-Select"));
        _deleteToolbarButton = IconButton(_palette, Icons.Delete, L("删除当前分类的记录", "Delete Items in Current Filter"), ShowDeleteConfirmation);
        _standardHeader = new Grid { ColumnSpacing = 12 };
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        foreach (var element in new FrameworkElement[]
        {
            IconButton(_palette, Icons.Refresh, L("回到最新记录", "Back to Latest"), ResetToLatest),
            _searchPill,
            BuildFilters(4),
            _collectingHost,
            countChip,
            _folderToolbarButton,
            _multiSelectToolbarButton,
            _deleteToolbarButton,
            IconButton(_palette, Icons.Settings, L("打开设置", "Open Settings"), OpenSettings),
            IconButton(_palette, Icons.Close, L("关闭复制面板（Esc）", "Close History Panel (Esc)"), Hide),
        })
        {
            element.VerticalAlignment = VerticalAlignment.Center;
            controls.Children.Add(element);
        }
        _standardHeader.Children.Add(controls);
        _multiSelectHeader = BuildMultiSelectHeader(compact: true);
        _multiSelectHeader.Visibility = Visibility.Collapsed;
        var expandedHost = new Grid();
        expandedHost.Children.Add(_standardHeader);
        expandedHost.Children.Add(_multiSelectHeader);
        _toolbarExpanded = ToolbarSurface(expandedHost, new Thickness(14, 6, 14, 6), 18);
        _toolbarExpanded.Visibility = Visibility.Collapsed;

        _toolbarHost = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, 6, 0, 0),
        };
        _toolbarHost.Children.Add(_toolbarCollapsed);
        _toolbarHost.Children.Add(_toolbarExpanded);
        _toolbarHost.PointerEntered += (_, _) =>
        {
            _pointerOverToolbar = true;
            ExpandToolbar();
        };
        _toolbarHost.PointerExited += (_, _) =>
        {
            _pointerOverToolbar = false;
            ScheduleToolbarCollapse();
        };
        _toolbarHost.SizeChanged += (_, _) => UpdateHitRegion();
        return _toolbarHost;
    }

    /// <summary>工具条的实色底：透明背景下必须保证控件可读。</summary>
    private Border ToolbarSurface(UIElement child, Thickness padding, double radius) => new()
    {
        Padding = padding,
        CornerRadius = new CornerRadius(_palette.CardCorner == 0 ? 0 : Math.Min(radius, _palette.PanelCorner)),
        Background = Palette.CardSurfaceBrush(_palette, selected: false),
        BorderBrush = Palette.CardBorderBrush(_palette, selected: false, hover: false),
        BorderThickness = new Thickness(1),
        Child = child,
    };

    private void ExpandToolbar()
    {
        _collapseTimer.Stop();
        if (_toolbarExpanded is null || _toolbarCollapsed is null) return;
        _toolbarExpanded.Visibility = Visibility.Visible;
        _toolbarCollapsed.Visibility = Visibility.Collapsed;
    }

    private void ScheduleToolbarCollapse()
    {
        if (!_clothesline || _pointerOverToolbar || !CanCollapseToolbar) return;
        _collapseTimer.Start();
    }

    private void CollapseToolbarIfIdle()
    {
        if (_pointerOverToolbar || !CanCollapseToolbar) return;
        CollapseToolbar();
    }

    private void CollapseToolbar()
    {
        _collapseTimer.Stop();
        if (_toolbarExpanded is null || _toolbarCollapsed is null) return;
        _toolbarExpanded.Visibility = Visibility.Collapsed;
        _toolbarCollapsed.Visibility = Visibility.Visible;
    }

    /// <summary>工具条里有正在进行的操作（搜索词、输入焦点、多选或浮层）时不能自动收起，否则会打断输入。</summary>
    private bool CanCollapseToolbar =>
        _search.Text.Length == 0 && !_searchFocused && _deleteDialog is null
        && _groupEditor is null && !_isMultiSelecting && !_toolbarMenuOpen && !_contextMenuOpen;

    private void UpdateCollapsedFilterChip()
    {
        if (!_clothesline || _collapsedFilterHost is null) return;
        _collapsedFilterHost.Children.Clear();
        if (_selectedTab == _settings.Current.HistoryTabs.DefaultTab)
        {
            _collapsedFilterHost.Visibility = Visibility.Collapsed;
            UpdateHitRegion();
            return;
        }
        var tint = TabTint(_selectedTab);
        var dot = new Ellipse
        {
            Width = 6,
            Height = 6,
            Fill = Palette.Brush(tint),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var text = Label(_selectedTab.Title(), 10.5, tint, FontWeights.SemiBold);
        text.VerticalAlignment = VerticalAlignment.Center;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        content.Children.Add(dot);
        content.Children.Add(text);
        var chip = new Border
        {
            Padding = new Thickness(7, 2.5, 7, 2.5),
            CornerRadius = new CornerRadius(_palette.CardCorner == 0 ? 0 : Math.Min(10, _palette.PillCorner)),
            Background = Palette.Brush(tint, _palette.IsDark ? 0.2 : 0.12),
            VerticalAlignment = VerticalAlignment.Center,
            Child = content,
        };
        _collapsedFilterHost.Children.Add(chip);
        _collapsedFilterHost.Visibility = Visibility.Visible;
        UpdateHitRegion();
    }

    // ───────────── 卡片与入场 ─────────────

    /// <summary>每次呼出：无搜索词时工具条收起（有搜索词时保持展开，因为收起胶囊里不含搜索框，与 CanCollapseToolbar 一致），接下来一小段时间内挂上的卡片从偏转位置晃回静止角度。</summary>
    private void BeginPresentation()
    {
        _pointerOverToolbar = false;
        // Windows 收起胶囊不含 _search（与 CanCollapseToolbar 一致，区别于 macOS 始终展示 PanelSearchField），有搜索词时保持展开。
        if (_search.Text.Length > 0) ExpandToolbar();
        else CollapseToolbar();
        UpdateCollapsedFilterChip();
        _trackingTarget = true;
        _introUntil = DateTimeOffset.Now + IntroDuration;
    }

    /// <summary>用户点了卡片就立即结束入场，整排卡片停止摆动。</summary>
    private void EndIntro()
    {
        if (!_clothesline) return;
        _introUntil = default;
        foreach (var slot in _slots) slot.CutIntro();
    }

    /// <summary>卡片复用时连同它的格子（夹子、摆动、拖拽）一起复用；刚呼出时重新播放入场摆动。</summary>
    private ClotheslineSlot SlotFor(IPanelCard card, Color? stackTint = null)
    {
        var intro = DateTimeOffset.Now < _introUntil;
        if (_slotCache.TryGetValue(card.Id, out var slot) && ReferenceEquals(slot.Card, card))
        {
            if (intro) slot.PlayIntro();
        }
        else
        {
            slot = new ClotheslineSlot(card, _palette, playIntro: intro, _animations, stackTint);
            if (card is HistoryCard) AttachDrag(slot);
            _slotCache[card.Id] = slot;
        }
        _slots.Add(slot);
        return slot;
    }

    // ───────────── 点击穿透与粘贴目标 ─────────────

    /// <summary>
    /// 只有工具条、横杆区和提示条接收鼠标（也只绘制这几块），其余透明区域的点击落到下层应用。
    /// 横杆区整条登记，与 mac 版相同：卡片间隙也算面板，不会误点到下层。
    /// </summary>
    private void UpdateHitRegion()
    {
        if (!_clothesline || _root.XamlRoot is null || _frame.Width == 0) return;
        var scale = Math.Max(0.5, _root.XamlRoot.RasterizationScale);
        int Px(double value) => (int)Math.Round(value * scale);
        var rects = new List<(int X, int Y, int Width, int Height)> { (0, Px(L.ToolbarZoneHeight), _frame.Width, Px(L.RailHeight)) };
        void Add(FrameworkElement? element, double side, double top, double bottom)
        {
            if (element is null || element.ActualWidth == 0) return;
            var bounds = element.TransformToVisual(_root).TransformBounds(new Windows.Foundation.Rect(0, 0, element.ActualWidth, element.ActualHeight));
            // 外扩一圈，留出描边和抗锯齿边缘。
            rects.Add((Px(bounds.X - side), Px(bounds.Y - top), Px(bounds.Width + 2 * side), Px(bounds.Height + top + bottom)));
        }
        Add(_toolbarHost, 2, 2, 2); // 工具条不画阴影（见 ClotheslineSlot），只留出描边
        Add(_banner, 8, 8, 8);
        Add(_deleteDialog?.Card, 16, 6, 20);
        Add(_groupEditor?.Card, 16, 6, 20);
        // 窗口区域按窗口坐标算，WinUI 在客户区外还留着一圈细框：整体平移到客户区，细框落在区域外被裁掉。
        var (clientX, clientY, clientWidth, _) = WindowHelper.ClientRectInWindow(Hwnd);
        for (var index = 0; index < rects.Count; index++)
        {
            var (x, y, width, height) = rects[index];
            var left = Math.Max(0, x);
            rects[index] = (clientX + left, clientY + y, Math.Min(clientWidth - left, width - (left - x)), height);
        }
        TransparentWindow.SetHitRegion(Hwnd, rects);
    }

    private void RememberExternalTarget()
    {
        var foreground = _pasteTarget.CaptureForeground(); // 自己的窗口会返回空
        if (!foreground.IsEmpty) _recentTarget = foreground;
    }

    private bool CursorInsideFrame()
    {
        var (x, y) = WindowHelper.CursorPosition();
        return x >= _frame.X && x < _frame.X + _frame.Width && y >= _frame.Y && y < _frame.Y + _frame.Height;
    }

    // ───────────── 拖拽到其他应用 ─────────────

    private async Task<bool> PrepareDragAsync(Guid sessionId, ClipboardRecord record, DataPackage data, ClotheslineSlot? slot = null)
    {
        if (_destroying || _isMultiSelecting || IsDragging || !AppWindow.IsVisible || _hiding) return false;
        EndIntro();
        if (slot is not null)
        {
            var idx = _slots.IndexOf(slot);
            if (idx >= 0) Select(idx);
        }
        _dragSession.Begin(sessionId);
        _liftedSlot = slot;
        _dragOrigin = WindowHelper.CursorPosition();
        _dragCancellation?.Dispose();
        _dragCancellation = null;
        try
        {
            _dragCancellation = new DragCancellationMonitor();
            await FillDragDataAsync(data, record);
        }
        catch (Exception error)
        {
            Log.Error("准备拖拽内容失败", error);
            CancelDragSession(sessionId);
            if (!_destroying) ShowDragFailedBanner();
            return false;
        }
        if (_destroying || !_dragSession.Matches(sessionId) || !AppWindow.IsVisible || _hiding)
        {
            CancelDragSession(sessionId);
            return false;
        }
        return true;
    }

    private bool ActivateDragSession(Guid sessionId, ClotheslineSlot? slot = null)
    {
        if (_destroying || !_dragSession.Matches(sessionId) || !AppWindow.IsVisible || _hiding)
        {
            CancelDragSession(sessionId);
            return false;
        }
        slot?.SetLifted(true);
        _root.Opacity = 0.25;
        TransparentWindow.SetMouseTransparent(Hwnd, true);
        return true;
    }

    private void CancelDragSession(Guid sessionId)
    {
        if (_dragSession.Matches(sessionId)) ResetDragState();
    }

    private void ResetDragState()
    {
        var hadState = _dragSession.IsActive || _dragCancellation is not null || _liftedSlot is not null || (_clothesline && _root.Opacity < 1);
        _dragSession.Reset();
        _dragCancellation?.Dispose();
        _dragCancellation = null;
        if (_liftedSlot is { } lifted)
        {
            lifted.SetLifted(false);
            lifted.ClearPointerState();
            _liftedSlot = null;
        }
        _folderGrid?.ResetDragVisuals();
        if (_clothesline)
        {
            _root.Opacity = 1;
            TransparentWindow.SetMouseTransparent(Hwnd, false);
            if (!_destroying) UpdateHitRegion();
        }
        if (hadState && !_destroying) DrainPendingReload();
    }

    private void ShowDragFailedBanner() => ShowBanner(
        L("无法拖放：原始数据不可用，或文件已被移动或删除。请重新复制后再试。", "Cannot drag: original data is unavailable, or the file was moved or deleted. Copy again and retry."),
        Icons.Warning,
        _palette.Danger);

    /// <summary>
    /// 卡片可以拖到其他应用里：对方接收拖放就直接放进去；不接收时切到落点所在的窗口模拟 Ctrl+V。
    /// 拖拽期间面板变淡，并且整个窗口暂时不接收鼠标，否则落点在面板范围内时下层应用收不到 drop。
    /// </summary>
    private void AttachDrag(ClotheslineSlot slot)
    {
        if (slot.Card is not HistoryCard recordCard) return;
        var element = recordCard.Element;
        element.CanDrag = true;
        Guid? slotDragSessionId = null;
        element.DragStarting += async (_, args) =>
        {
            var sessionId = Guid.NewGuid();
            var prepared = false;
            var deferral = args.GetDeferral();
            try
            {
                args.AllowedOperations = DataPackageOperation.Copy;
                prepared = await PrepareDragAsync(sessionId, recordCard.Record, args.Data, slot);
                if (prepared)
                {
                    slotDragSessionId = sessionId;
                }
                else
                {
                    args.Cancel = true;
                }
            }
            finally
            {
                deferral.Complete();
            }
            if (prepared && !ActivateDragSession(sessionId, slot))
            {
                if (slotDragSessionId == sessionId) slotDragSessionId = null;
            }
        };
        element.DropCompleted += async (_, args) =>
        {
            var sessionId = slotDragSessionId;
            slotDragSessionId = null;
            if (sessionId is { } id)
            {
                await EndDragAsync(id, recordCard.Record, args.DropResult, slot, closesFolder: false);
            }
        };
    }

    private async Task FillDragDataAsync(DataPackage data, ClipboardRecord record)
    {
        data.RequestedOperation = DataPackageOperation.Copy;
        if (record.Kind == ClipboardKind.Image)
        {
            var path = _history.ImageFilePath(record);
            if (path is null || !File.Exists(path)) throw new FileNotFoundException(L("图片文件已不存在", "Image file no longer exists"), record.ImagePath);
            var file = await StorageFile.GetFileFromPathAsync(path);
            data.SetBitmap(RandomAccessStreamReference.CreateFromFile(file));
            return;
        }
        var text = record.Text ?? record.UrlString ?? record.Preview;
        data.SetText(text);
        if (record.Kind == ClipboardKind.Link && Uri.TryCreate(text, UriKind.Absolute, out var uri)) data.SetWebLink(uri);
    }

    private async Task EndDragAsync(Guid sessionId, ClipboardRecord record, DataPackageOperation result, ClotheslineSlot? slot, bool closesFolder)
    {
        if (_destroying || !_dragSession.Matches(sessionId)) return;
        var (x, y) = WindowHelper.CursorPosition();
        var cancelledByUser = _dragCancellation?.Cancelled == true;
        var origin = _dragOrigin;
        var folderHwnd = _folderGrid?.Hwnd ?? 0;
        // 窗口还不接收鼠标时取落点窗口，否则拿到的会是面板自己或收藏夹弹窗。
        var dropWindow = TransparentWindow.TopLevelWindowAt(x, y);

        _dragSession.Reset();
        _dragCancellation?.Dispose();
        _dragCancellation = null;
        if (_liftedSlot is { } lifted)
        {
            lifted.SetLifted(false);
            lifted.ClearPointerState();
        }
        if (slot is not null && !ReferenceEquals(slot, _liftedSlot))
        {
            slot.SetLifted(false);
            slot.ClearPointerState();
        }
        _liftedSlot = null;
        _folderGrid?.ResetDragVisuals();
        if (closesFolder) _folderGrid?.ClosePopup(refocusParent: false);
        TransparentWindow.SetMouseTransparent(Hwnd, false);
        UpdateHitRegion();
        _root.Opacity = 1;

        var scale = Math.Max(0.5, _root.XamlRoot?.RasterizationScale ?? 1);
        var distance = Math.Sqrt(Math.Pow(x - origin.X, 2) + Math.Pow(y - origin.Y, 2)) / scale;
        switch (ClotheslineDropPolicy.Outcome(result != DataPackageOperation.None, distance, cancelledByUser))
        {
            case ClotheslineDropOutcome.AcceptedNatively:
                ShowBanner(L("已拖放到目标应用", "Dropped into target app"), Icons.Paste, _palette.Accent);
                DrainPendingReload();
                return;
            case ClotheslineDropOutcome.Cancelled:
                ShowBanner(L("已取消拖放", "Drag canceled"), Icons.Close, _palette.TextMuted);
                DrainPendingReload();
                return;
        }

        // 目标不接收拖放：切到落点所在的窗口模拟粘贴；落点找不到窗口时用当前的粘贴目标兜底。
        var target = dropWindow != 0 && dropWindow != Hwnd && dropWindow != folderHwnd ? new WindowHandle(dropWindow) : PasteTargetWindow;
        try
        {
            if (target.IsEmpty)
            {
                await _history.CopyAsync(record);
                ShowBanner(L("已复制到剪贴板", "Copied to clipboard"), Icons.Copy, _palette.TextMuted);
                DrainPendingReload();
                return;
            }
            HideNow();
            if (await _history.PasteAsync(record, target) == PasteOutcome.CopiedOnly)
            {
                Notice?.Invoke(this, L("已复制到剪贴板，请在目标窗口手动粘贴。", "Copied to clipboard. Paste manually in the target window."));
            }
            RefreshClotheslineAfterDismiss();
        }
        catch (Exception error)
        {
            Log.Error("拖放粘贴失败", error);
            Notice?.Invoke(this, L($"粘贴失败：{error.Message}", $"Paste failed: {error.Message}"));
        }
    }

    private static Color Gray(double white)
    {
        var value = (byte)Math.Round(white * 255);
        return Color.FromArgb(0xFF, value, value, value);
    }
}
