using System.Diagnostics;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.App.Services;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;
using PastePlus.Native.Lifecycle;
using PastePlus.Native.Windowing;
using PastePlus.Updates;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.UI;
using WinRT;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 设置窗口，布局对应 mac 版 SettingsPanelView：左侧 178 宽的侧栏（品牌、分区、版本号），
/// 右侧是分区标题和一组组“设置卡片”。
/// </summary>
public sealed partial class SettingsWindow : Window
{
    private const long MB = 1024 * 1024;
    private const double WindowWidth = 680;
    private const double WindowHeight = 480;
    private const double SidebarWidth = 196;

    private sealed record Section(string Key, string TitleZh, string TitleEn, string SubtitleZh, string SubtitleEn, string Glyph, Color Tint)
    {
        public string Title => L(TitleZh, TitleEn);
        public string Subtitle => L(SubtitleZh, SubtitleEn);
    }

    // 分区顺序与 mac 相同（通用、外观、截图、历史、录屏、快捷键……），颜色沿用 mac 版的系统色。
    // mac 的「权限」分区在 Windows 上没有对应（不需要辅助功能 / 屏幕录制授权），不设。
    private static readonly Section[] Sections =
    [
        new("general", "通用", "General", "启动、语言、监听、文件保存与软件更新。", "Startup, language, monitoring, file saving, and updates.", Icons.Settings, Rgb(0x0A84FF)),
        new("theme", "主题", "Appearance", "选择面板的配色。", "Choose panel appearance and colors.", Icons.Palette, Rgb(0xAF52DE)),
        new("screenshot", "截图", "Screenshot", "输出样式、标注与选区记忆。", "Output style, annotations, and region memory.", Icons.Image, Rgb(0x30B0C7)),
        new("storage", "历史与存储", "History & Storage", "控制历史记录的数量、容量与保留时间。", "Manage history limits, storage, and retention.", Icons.Storage, Rgb(0xFF9500)),
        new("recording", "录屏", "Recording", "录制参数、画面叠加、声音与自动运镜。", "Capture settings, overlays, audio, and auto-zoom.", Icons.Record, Rgb(0xFF3B30)),
        new("hotkeys", "快捷键", "Shortcuts", "全局与面板内的键盘快捷键。", "Global and in-panel keyboard shortcuts.", Icons.Keyboard, Rgb(0x30B0C7)),
        new("quick-actions", "快速操作", "Quick Actions", "为常用历史配置粘贴与下载快捷键。", "Configure direct paste, pin, and download shortcuts.", Icons.Paste, Rgb(0xFF9500)),
        new("diagnostics", "诊断", "Diagnostics", "导出运行日志，协助排查问题。", "Export diagnostic logs and send feedback.", Icons.Diagnostic, Rgb(0x34C759)),
    ];

    private readonly SettingsService _settings;
    private readonly HistoryService _history;
    private readonly UpdateService? _updates;
    private readonly AppPaths _paths;
    private readonly Action _restartForUpdate;
    private readonly Action<string> _moveData;
    private readonly Grid _root = new();
    private Palette _palette = Palette.Paper;
    private Grid? _sidebar;
    private Slider? _opacitySlider;
    private TextBlock? _opacityValueLabel;
    private Border? _opacityResetButton;
    private bool _updatingOpacitySlider;
    private ScrollViewer _detail = null!;
    private int _section;
    private TextBlock? _usage;
    private Action? _detachPage;
    private DeleteConfirmationView? _clearDialog;
    private UiTimer? _versionTimer;
    private bool _closed;

    /// <param name="restartForUpdate">由 App 提供：先关闭托盘图标和数据库，再重启完成更新。</param>
    /// <param name="moveData">由 App 提供：记下新的数据位置并重启，重启后在打开数据库之前移动数据。</param>
    public SettingsWindow(SettingsService settings, HistoryService history, UpdateService? updates, AppPaths paths, Action restartForUpdate, Action<string> moveData)
    {
        _restartForUpdate = restartForUpdate;
        _moveData = moveData;
        _settings = settings;
        _history = history;
        _updates = updates;
        _paths = paths;
        Content = _root;
        // 清空历史的确认框打开时，方向键、Tab、Enter、Esc 先交给它。
        _root.PreviewKeyDown += (_, args) =>
        {
            if (_clearDialog?.HandleKey(args.Key) == true) args.Handled = true;
        };

        // 记录数随复制、删除、清理变化，“历史与存储”页的统计要跟着刷新。
        EventHandler onHistoryChanged = (_, _) => DispatcherQueue.TryEnqueue(UpdateUsage);
        _history.Changed += onHistoryChanged;
        this.WhenClosed(() =>
        {
            _closed = true;
            _history.Changed -= onHistoryChanged;
            _detachPage?.Invoke();
            _detachPage = null;
            _usage = null;
            _sidebar = null;
            _opacitySlider = null;
            _opacityValueLabel = null;
            _opacityResetButton = null;
            _versionTimer?.Dispose();
            _versionTimer = null;
        });

        Title = L("PastePlus 设置", "PastePlus Settings");
        if (AppWindow.Presenter.Kind == AppWindowPresenterKind.Overlapped)
        {
            var presenter = AppWindow.Presenter.As<OverlappedPresenter>();
            var scale = Math.Max(0.5, WindowHelper.ScaleFor(Hwnd));
            presenter.PreferredMinimumWidth = (int)(660 * scale);
            presenter.PreferredMinimumHeight = (int)(420 * scale);
        }
        PlaceOnCurrentDisplay();
        AppWindow.SetIcon(AppInfo.IconPath);
    }

    private nint Hwnd => Win32Interop.GetWindowFromWindowId(AppWindow.Id);

    public void ApplyTheme(AppTheme theme)
    {
        var palette = Palette.For(theme, _settings.Current.SurfaceSolidityFor(theme));
        if (_root.Children.Count > 0 && palette == _palette) return;
        if (_root.Children.Count > 0 && palette.ThemeId == _palette.ThemeId && palette.IsDark == _palette.IsDark)
        {
            _palette = palette;
            ApplyWindowBackdrop(this, _root, _palette);
            if (_sidebar is not null) _sidebar.Background = Palette.Brush(_palette.BgSidebar);
            var solidity = _palette.SurfaceSolidity;
            if (_opacityValueLabel is not null) _opacityValueLabel.Text = FormatOpacitySolidity(solidity);
            if (_opacityResetButton is not null)
            {
                _opacityResetButton.Opacity = solidity > 0 ? 1 : 0.42;
                _opacityResetButton.IsHitTestVisible = solidity > 0;
            }
            if (_opacitySlider is not null)
            {
                var targetValue = Math.Round(solidity * 100);
                if (Math.Abs(_opacitySlider.Value - targetValue) > 1e-6)
                {
                    _updatingOpacitySlider = true;
                    try { _opacitySlider.Value = targetValue; }
                    finally { _updatingOpacitySlider = false; }
                }
            }
            return;
        }
        _palette = palette;
        Build();
        WindowHelper.UseDarkTitleBar(Hwnd, _palette.IsDark);
    }

    public void ApplyLanguage()
    {
        Title = L("PastePlus 设置", "PastePlus Settings");
        Build();
    }

    /// <summary>按分区名打开（命令行 <c>--settings 录屏</c> 或 <c>--settings recording</c>）；找不到就停在当前页。</summary>
    public void ShowSection(string title)
    {
        var trimmed = title.Trim();
        var index = Array.FindIndex(Sections, section =>
            section.Key.Equals(trimmed, StringComparison.OrdinalIgnoreCase)
            || section.TitleZh.Equals(trimmed, StringComparison.OrdinalIgnoreCase)
            || section.TitleEn.Equals(trimmed, StringComparison.OrdinalIgnoreCase));
        if (index >= 0) ShowSection(index);
    }

    /// <summary>托盘“检查更新”打开设置时，直接显示“通用”页里的更新卡片。</summary>
    public void ShowUpdates()
    {
        ShowSection(0);
        if (_updates is not null) _ = _updates.CheckAndDownloadAsync();
    }

    /// <summary>按显示器缩放换算窗口尺寸，屏幕较小时缩到工作区以内，并居中。</summary>
    private void PlaceOnCurrentDisplay()
    {
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest).WorkArea;
        var scale = WindowHelper.ScaleFor(Hwnd);
        var width = Math.Min((int)(WindowWidth * scale), area.Width);
        var height = Math.Min((int)(WindowHeight * scale), area.Height);
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
    }

    // ───────────── 框架 ─────────────

    private void Build()
    {
        _sidebar = null;
        _opacitySlider = null;
        _opacityValueLabel = null;
        _opacityResetButton = null;
        _root.Children.Clear();
        _clearDialog = null;
        _root.ColumnDefinitions.Clear();
        _root.Resources.Clear();
        _root.RequestedTheme = _palette.ElementTheme;
        ApplyWindowBackdrop(this, _root, _palette);
        // 轻量样式：开关、勾选框、强调按钮等系统控件的强调色换成主题的 accent。
        ApplySystemControlTheme(_root, _palette);
        _root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(SidebarWidth) });
        _root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
        _root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var divider = new Border { Background = Palette.Brush(_palette.Border) };
        Grid.SetColumn(divider, 1);
        _detail = new ScrollViewer { Padding = new Thickness(28, 24, 28, 26) };
        Grid.SetColumn(_detail, 2);
        _sidebar = BuildSidebar();
        _root.Children.Add(_sidebar);
        _root.Children.Add(divider);
        _root.Children.Add(_detail);
        ShowSection(_section);
    }

    private Grid BuildSidebar()
    {
        var sidebar = new Grid { Background = Palette.Brush(_palette.BgSidebar) };
        sidebar.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        sidebar.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        sidebar.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var brand = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(14, 18, 14, 14) };
        brand.Children.Add(new Image { Width = 18, Height = 18, Source = new BitmapImage(new Uri(AppInfo.IconPath)) });
        brand.Children.Add(Label("PastePlus", 14, _palette.TextPrimary, FontWeights.SemiBold));
        sidebar.Children.Add(brand);

        var nav = new StackPanel { Spacing = 4, Padding = new Thickness(10, 0, 10, 0) };
        for (var i = 0; i < Sections.Length; i++) nav.Children.Add(NavItem(i));
        Grid.SetRow(nav, 1);
        sidebar.Children.Add(nav);

        // 版本号：点击复制，方便反馈问题时附上。
        var version = Label(AppInfo.VersionLabel, 11, _palette.TextMuted, FontWeights.Medium);
        version.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        var footer = new StackPanel { Spacing = 4, Padding = new Thickness(14, 0, 14, 16) };
        footer.Children.Add(Label(L("版本", "Version"), 10, _palette.TextMuted, FontWeights.SemiBold));
        footer.Children.Add(version);
        ToolTipService.SetToolTip(version, L("点击复制版本号", "Click to copy version"));
        _versionTimer?.Dispose();
        _versionTimer = new UiTimer(DispatcherQueue, TimeSpan.FromSeconds(1.5), () => version.Text = AppInfo.VersionLabel);
        version.Tapped += (_, _) =>
        {
            try
            {
                var data = new DataPackage();
                data.SetText(AppInfo.VersionLabel);
                Clipboard.SetContent(data);
                version.Text = L("已复制", "Copied");
                _versionTimer?.Restart();
            }
            catch (Exception error) { Log.Error("复制版本号失败", error); }
        };
        var changelogLink = Label(L("更新日志 ↗", "Release Notes ↗"), 11, _palette.Accent, FontWeights.Medium);
        changelogLink.Margin = new Thickness(0, 2, 0, 0);
        ToolTipService.SetToolTip(changelogLink, L("在浏览器中查看本次及历史更新内容", "View current and past release notes in your browser"));
        changelogLink.PointerEntered += (_, _) => changelogLink.Opacity = 0.78;
        changelogLink.PointerExited += (_, _) => changelogLink.Opacity = 1;
        changelogLink.Tapped += (_, _) => ExternalLinks.Open(UpdateConfig.ChangelogUri(AppInfo.Version));
        footer.Children.Add(changelogLink);
        Grid.SetRow(footer, 2);
        sidebar.Children.Add(footer);
        return sidebar;
    }

    private Border NavItem(int index)
    {
        var section = Sections[index];
        var selected = index == _section;
        var navOuterCorner = Math.Min(8, _palette.ControlCorner);
        var navIconCorner = Math.Max(0, Math.Min(6, navOuterCorner - 2));
        var icon = new Border
        {
            Width = 24,
            Height = 24,
            CornerRadius = new CornerRadius(navIconCorner),
            Background = Palette.Brush(selected ? section.Tint : Color.FromArgb(0, 0, 0, 0)),
            Child = Glyph(section.Glyph, 13, selected ? Color.FromArgb(0xFF, 0xFF, 0xFF, 0xFF) : _palette.TextMuted),
        };
        var text = Label(section.Title, 13, selected ? _palette.TextPrimary : _palette.TextMuted, selected ? FontWeights.SemiBold : FontWeights.Medium);
        text.VerticalAlignment = VerticalAlignment.Center;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center };
        content.Children.Add(icon);
        content.Children.Add(text);

        var layout = new Grid();
        if (selected)
        {
            var barRadius = Math.Min(_palette.AccentBarWidth / 2, _palette.ControlCorner);
            layout.Children.Add(new Rectangle
            {
                Width = _palette.AccentBarWidth,
                Height = 18,
                RadiusX = barRadius,
                RadiusY = barRadius,
                Fill = AccentGradient(_palette),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(-6, 0, 0, 0),
            });
        }
        layout.Children.Add(content);

        var item = new Border
        {
            MinHeight = 32,
            Padding = new Thickness(10, 4, 10, 4),
            CornerRadius = new CornerRadius(navOuterCorner),
            BorderThickness = new Thickness(1),
            Child = layout,
        };
        void Paint(bool hover)
        {
            item.Background = Palette.Brush(selected ? _palette.SelectedFill : hover ? _palette.BgHighlight : Color.FromArgb(0, 0, 0, 0));
            item.BorderBrush = Palette.Brush(selected ? Palette.Alpha(_palette.Accent, 0.40) : hover ? Palette.Alpha(_palette.Accent, 0.28) : Color.FromArgb(0, 0, 0, 0));
        }
        Paint(false);
        item.PointerEntered += (_, _) => Paint(true);
        item.PointerExited += (_, _) => Paint(false);
        item.Tapped += (_, _) => ShowSection(index);
        return item;
    }

    private void ShowSection(int index)
    {
        var changed = index != _section || _root.Children.Count == 0;
        _section = index;
        if (changed && _root.Children.Count > 0)
        {
            // 侧栏的选中状态跟着变：只重建侧栏。
            _root.Children.RemoveAt(0);
            _sidebar = BuildSidebar();
            _root.Children.Insert(0, _sidebar);
        }
        _detachPage?.Invoke();
        _detachPage = null;
        _usage = null;
        _opacitySlider = null;
        _opacityValueLabel = null;
        _opacityResetButton = null;

        var section = Sections[index];
        var page = new StackPanel { Spacing = 20, MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Stretch };
        var heading = new StackPanel { Spacing = 4 };
        heading.Children.Add(Label(section.Title, 22, _palette.TextPrimary, FontWeights.SemiBold));
        heading.Children.Add(Label(section.Subtitle, 11, _palette.TextMuted, FontWeights.Medium));
        page.Children.Add(heading);
        switch (section.Key)
        {
            case "general": BuildGeneral(page); break;
            case "theme": BuildTheme(page); break;
            case "screenshot": BuildScreenshot(page); break;
            case "storage": BuildStorage(page); break;
            case "recording": BuildRecording(page); break;
            case "hotkeys": BuildHotKeys(page); break;
            case "quick-actions": BuildQuickActions(page); break;
            case "diagnostics": BuildDiagnostics(page); break;
        }
        _detail.Content = page;
        _detail.ChangeView(null, 0, null, disableAnimation: true);
    }

    // ───────────── 各分区 ─────────────

    private void BuildGeneral(StackPanel page)
    {
        var current = _settings.Current;
        page.Children.Add(Group(L("基本", "Basic"), null,
            Row(L("语言", "Language"), L("默认跟随系统语言，可随时切换中英文。", "Follows system language by default; switch anytime."),
                Segmented([L("跟随系统", "System"), "简体中文", "English"], (int)current.Language,
                    index => _settings.Update(s => s with { Language = (PastePlus.Core.Localization.AppLanguage)index }))),
            Row(L("暂停监听剪贴板", "Pause Clipboard Monitoring"), L("开启后，新复制的内容不会保存到历史。", "When enabled, newly copied items will not be saved to history."),
                Toggle(current.IsMonitoringPaused, on => _settings.Update(s => s with { IsMonitoringPaused = on }))),
            Row(L("开机自动启动", "Launch at Startup"), L("登录 Windows 后在托盘中静默运行。", "Start silently in the system tray when you sign in to Windows."), Toggle(AutoStart.IsEnabled, on =>
            {
                try { AutoStart.SetEnabled(on); }
                catch (Exception error) { Log.Error("设置开机自启失败", error); }
            })),
            Row(L("点击面板外区域时自动隐藏", "Auto-Hide on Click Outside"), null,
                Toggle(current.AutoHidePanels, on => _settings.Update(s => s with { AutoHidePanels = on })))));
        // 跟随光标的面板出现在指针旁边，上下贴靠只对卡片栏和晾衣架生效；该形态下整行按禁用样式显示（mac 同样禁用）。
        var placement = Row(L("历史面板位置", "History Panel Position"), L("只对卡片栏和晾衣架生效。", "Applies to Card Bar and Clothesline styles only."),
            Segmented([L("底部", "Bottom"), L("顶部", "Top")], (int)current.HistoryPanelPlacement,
                index => _settings.Update(s => s with { HistoryPanelPlacement = (HistoryPanelPlacement)index })));
        void SyncPlacement(HistoryPanelStyle style)
        {
            placement.Opacity = style == HistoryPanelStyle.Cursor ? 0.56 : 1;
            placement.IsHitTestVisible = style != HistoryPanelStyle.Cursor;
        }
        SyncPlacement(current.HistoryPanelStyle);
        string TodoPlacementDetail(bool openInHistory) => openInHistory
            ? L("待办快捷键当前会改为打开历史面板；独立待办面板仍贴靠在屏幕右侧或左侧边缘。", "The Todos shortcut currently opens in History; the standalone Todos panel still docks to the right or left edge.")
            : L("贴靠在屏幕的右侧或左侧边缘。", "Dock to the right or left edge of the screen.");
        var todoPlacement = Row(L("待办面板位置", "Todos Panel Position"), TodoPlacementDetail(current.OpenTodoInHistoryPanel),
            Segmented([L("右侧", "Right"), L("左侧", "Left")], current.TodoPanelOnLeft ? 1 : 0, index => _settings.Update(s => s with { TodoPanelOnLeft = index == 1 })));
        var todoPlacementDetail = todoPlacement.Children[0] is StackPanel todoTextStack && todoTextStack.Children.Count > 1
            ? todoTextStack.Children[1] as TextBlock
            : null;
        page.Children.Add(Group(L("面板布局", "Panel Layout"), null,
            Row(L("历史面板形态", "History Panel Style"), L("晾衣架：透明背景，卡片夹在横杆上，可以拖到其他应用里粘贴。跟随光标：在鼠标旁弹出紧凑面板，可直接搜索、Tab 切换分类、方向键选择。", "Clothesline: transparent bar where cards clip onto a rail and can be dragged into other apps. At Cursor: compact panel near the pointer with search, Tab switching, and arrow navigation."),
                Segmented([L("卡片栏", "Card Bar"), L("晾衣架", "Clothesline"), L("跟随光标", "At Cursor")], (int)current.HistoryPanelStyle, index =>
                {
                    _settings.Update(s => s with { HistoryPanelStyle = (HistoryPanelStyle)index });
                    SyncPlacement((HistoryPanelStyle)index);
                })),
            placement,
            todoPlacement));

        page.Children.Add(BuildHistoryTabsGroup(() =>
        {
            if (todoPlacementDetail is not null)
            {
                todoPlacementDetail.Text = TodoPlacementDetail(_settings.Current.OpenTodoInHistoryPanel);
            }
        }));

        page.Children.Add(BuildFileSavingGroup());

        var changelogRow = Row(
            L("更新日志", "Release Notes"),
            L($"查看 v{AppInfo.Version} 及历史版本的更新内容。", $"View release notes for v{AppInfo.Version} and earlier versions."),
            ActionButton(L("查看更新日志", "View Notes"), accent: false, () => ExternalLinks.Open(UpdateConfig.ChangelogUri(AppInfo.Version))));

        if (_updates is null)
        {
            page.Children.Add(Group(L("更新", "Updates"), null,
                Row(L("软件更新", "Software Updates"), L("这个版本没有配置自动更新。", "Automatic updates are not configured in this build."), new TextBlock()),
                changelogRow));
            return;
        }
        var status = Label("", 11, _palette.TextMuted, FontWeights.Medium);
        status.TextWrapping = TextWrapping.Wrap;
        status.VerticalAlignment = VerticalAlignment.Center;
        var button = ActionButton(L("检查更新", "Check Now"), accent: false, () => { });

        var notesHeading = Label("", 12, _palette.TextPrimary, FontWeights.SemiBold);
        var notesOpenWeb = Label(L("在网页查看 ↗", "View on Web ↗"), 11, _palette.Accent, FontWeights.Medium);
        notesOpenWeb.VerticalAlignment = VerticalAlignment.Center;
        notesOpenWeb.PointerEntered += (_, _) => notesOpenWeb.Opacity = 0.78;
        notesOpenWeb.PointerExited += (_, _) => notesOpenWeb.Opacity = 1;
        string? notesVersion = null;
        notesOpenWeb.Tapped += (_, _) => ExternalLinks.Open(UpdateConfig.ChangelogUri(notesVersion ?? AppInfo.Version));
        var notesHeader = new Grid();
        notesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        notesHeader.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(notesOpenWeb, 1);
        notesHeader.Children.Add(notesHeading);
        notesHeader.Children.Add(notesOpenWeb);

        var notesContent = new StackPanel { Spacing = 8 };
        var notesScroller = new ScrollViewer
        {
            MaxHeight = 180,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = notesContent,
        };
        var notesInner = new StackPanel { Spacing = 8 };
        notesInner.Children.Add(notesHeader);
        notesInner.Children.Add(notesScroller);
        var notesBox = new Border
        {
            Margin = new Thickness(14, 0, 14, 12),
            Padding = new Thickness(12, 10, 12, 10),
            CornerRadius = new CornerRadius(_palette.ControlCorner),
            Background = Palette.Brush(_palette.BgHighlight),
            BorderBrush = Palette.Brush(_palette.Border),
            BorderThickness = new Thickness(1),
            Visibility = Visibility.Collapsed,
            Child = notesInner,
        };

        void Refresh(UpdateState state)
        {
            status.Text = state.Status switch
            {
                UpdateStatus.Unavailable => state.Message ?? L("不可用", "Unavailable"),
                UpdateStatus.Checking => L("正在检查…", "Checking…"),
                UpdateStatus.Downloading => state.Download is { } download
                    ? L($"正在下载 v{state.Version}：{download.Describe()}", $"Downloading v{state.Version}: {download.Describe()}")
                    : L($"正在下载 v{state.Version}（{state.Progress}%）", $"Downloading v{state.Version} ({state.Progress}%)"),
                UpdateStatus.UpToDate => L("已是最新版本", "You're up to date"),
                UpdateStatus.Available => L($"v{state.Version} 可以更新了", $"v{state.Version} is available"),
                UpdateStatus.ReadyToRestart => _settings.Current.AutoInstallUpdates
                    ? L($"v{state.Version} 已下载。点「立即安装」马上更新，或在面板、钉图都关闭后自动安装。", $"v{state.Version} downloaded. Click Install Now or it will install automatically when PastePlus is idle.")
                    : L($"v{state.Version} 已下载，重启后完成更新", $"v{state.Version} downloaded. Restart to finish updating."),
                UpdateStatus.Failed => L($"更新失败：{state.Message}", $"Update failed: {state.Message}"),
                _ => "",
            };
            SetButtonText(button, state.Status switch
            {
                UpdateStatus.ReadyToRestart => L("立即安装", "Install Now"),
                UpdateStatus.Available => L("下载并安装", "Download"),
                _ => L("检查更新", "Check Now"),
            });
            button.IsEnabled = state.Status is not (UpdateStatus.Checking or UpdateStatus.Downloading or UpdateStatus.Unavailable);

            var sections = state.Status is UpdateStatus.Available or UpdateStatus.ReadyToRestart
                ? ReleaseNotesParser.ParseMarkdown(state.Message)
                : [];
            notesContent.Children.Clear();
            if (sections.Count > 0)
            {
                notesVersion = state.Version;
                notesHeading.Text = string.IsNullOrWhiteSpace(state.Version)
                    ? L("新版本更新内容", "What's New")
                    : L($"v{state.Version} 更新内容", $"What's New in v{state.Version}");
                foreach (var section in sections)
                {
                    var block = new StackPanel { Spacing = 3 };
                    block.Children.Add(Label(section.Title, 11, _palette.Accent, FontWeights.SemiBold));
                    foreach (var item in section.Items)
                    {
                        var line = Label($"• {item}", 11, _palette.TextSecondary);
                        line.TextWrapping = TextWrapping.Wrap;
                        block.Children.Add(line);
                    }
                    notesContent.Children.Add(block);
                }
                notesBox.Visibility = Visibility.Visible;
            }
            else
            {
                notesVersion = null;
                notesBox.Visibility = Visibility.Collapsed;
            }
        }
        Refresh(_updates.State);
        EventHandler<UpdateState> onChanged = (_, state) => DispatcherQueue.TryEnqueue(() => Refresh(state));
        _updates.StateChanged += onChanged;
        _detachPage = () => _updates.StateChanged -= onChanged;
        button.Click += async (_, _) =>
        {
            try
            {
                if (_updates.State.Status == UpdateStatus.ReadyToRestart) _restartForUpdate();
                else await _updates.CheckAndDownloadAsync();
            }
            catch (Exception error) { Log.Error("检查更新失败", error); }
        };
        var current2 = _settings.Current;
        Grid? installRow = null;
        var autoCheck = Toggle(current2.AutoCheckUpdates, on =>
        {
            _settings.Update(s => s with { AutoCheckUpdates = on });
            if (installRow is not null) { installRow.Opacity = on ? 1 : 0.56; installRow.IsHitTestVisible = on; }
        });
        installRow = Row(L("自动下载并安装", "Auto-Install Updates"), L("在后台下载新版本，空闲时自动安装并重新打开 PastePlus，完成后发送系统通知。", "Downloads updates in the background and installs when PastePlus is idle, then notifies you after relaunch."),
            Toggle(current2.AutoInstallUpdates, on => _settings.Update(s => s with { AutoInstallUpdates = on })));
        installRow.Opacity = current2.AutoCheckUpdates ? 1 : 0.56;
        installRow.IsHitTestVisible = current2.AutoCheckUpdates;
        page.Children.Add(Group(L("更新", "Updates"), null,
            Row(L("软件更新", "Software Updates"), null, button),
            new Border { Padding = new Thickness(14, 0, 14, 9), Child = status },
            notesBox,
            Row(L("自动检查更新", "Auto-Check Updates"), L("每小时检查一次，发现新版本时发送系统通知。", "Checks hourly and sends a notification when a new version is available."), autoCheck),
            installRow,
            changelogRow));
    }

    /// <summary>通用 › 文件保存：统一管理图片/下载保存位置与录屏保存位置（从「录屏」迁入）。</summary>
    private StackPanel BuildFileSavingGroup()
    {
        var current = _settings.Current;

        StackPanel FolderPickerControl(
            string initialPath,
            string pickerTitle,
            Func<string> currentPath,
            Action<string> applyPath)
        {
            var pathLabel = Label("", 11, _palette.TextMuted, FontWeights.Medium);
            pathLabel.TextTrimming = TextTrimming.CharacterEllipsis;
            pathLabel.MaxWidth = 176;
            pathLabel.VerticalAlignment = VerticalAlignment.Center;

            Border resetButton = null!;
            void Refresh(string configured)
            {
                var custom = !string.IsNullOrWhiteSpace(configured);
                pathLabel.Text = custom ? configured : L("默认（下载）", "Default (Downloads)");
                ToolTipService.SetToolTip(pathLabel, custom ? configured : ExportPaths.SystemDownloads());
                resetButton.Visibility = custom ? Visibility.Visible : Visibility.Collapsed;
            }

            resetButton = IconButton(_palette, Icons.Refresh, L("恢复默认（下载）", "Reset to Default (Downloads)"), () =>
            {
                applyPath("");
                Refresh("");
            });
            AutomationProperties.SetName(resetButton, L("恢复默认（下载）", "Reset to Default (Downloads)"));

            var changeButton = ActionButton(L("更改…", "Change…"), accent: false, () =>
            {
                try
                {
                    var start = currentPath() is { Length: > 0 } saved ? saved : ExportPaths.SystemDownloads();
                    if (FolderDialog.Choose(Hwnd, pickerTitle, start, L("保存到这里", "Save Here")) is not { } picked) return;
                    applyPath(picked);
                    Refresh(picked);
                }
                catch (Exception error)
                {
                    Log.Error("选择保存位置失败", error);
                    MessageBoxes.Error(Hwnd, "PastePlus", L($"无法打开文件夹选择框：{error.Message}", $"Unable to open folder picker: {error.Message}"));
                }
            });

            Refresh(initialPath);
            var control = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            control.Children.Add(pathLabel);
            control.Children.Add(changeButton);
            control.Children.Add(resetButton);
            return control;
        }

        var exportControl = FolderPickerControl(
            current.ExportDirectoryPath,
            L("选择图片与下载保存位置", "Choose Images & Downloads Folder"),
            () => _settings.Current.ExportDirectoryPath,
            path => _settings.Update(s => s with { ExportDirectoryPath = path }));

        var recordingControl = FolderPickerControl(
            current.Recording.Directory,
            L("选择录屏保存位置", "Choose Recording Save Folder"),
            () => _settings.Current.Recording.Directory,
            path => _settings.Update(s => s with { Recording = s.Recording with { Directory = path } }));

        return Group(L("文件保存", "File Saving"), null,
            Row(
                L("图片与下载位置", "Images & Downloads"),
                L("用于截图保存、钉图保存、历史下载、拼图与二维码导出。", "Used for screenshots, pinned images, downloads, collages, and QR exports."),
                exportControl),
            Row(
                L("录屏保存位置", "Recording Save Location"),
                L("不询问时录完直接保存到这里；询问时也会默认打开此目录。", "Recordings save here when prompt is off, and Save As opens here."),
                recordingControl),
            Row(
                L("录屏每次询问保存位置", "Always Ask for Recordings"),
                null,
                Toggle(current.Recording.AskOutputPath, on => _settings.Update(s => s with { Recording = s.Recording with { AskOutputPath = on } }))));
    }

    private void BuildTheme(StackPanel page)
    {
        var theme = _settings.Current.Theme;
        var matchSystemToggle = Toggle(theme == AppTheme.System, on =>
        {
            var next = on ? AppTheme.System : (_palette.IsDark ? AppTheme.Ink : AppTheme.Paper);
            // 延后到下一次消息循环再写设置，避免在 ToggleSwitch.Toggled 处理期间同步重建整棵视觉树。
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!_closed) _settings.Update(s => s with { Theme = next });
            });
        });
        AutomationProperties.SetName(matchSystemToggle, L("跟随系统深浅色", "Match System Appearance"));
        page.Children.Add(Group(L("外观", "Appearance"), null,
            Row(L("跟随系统深浅色", "Match System Appearance"), L("开启后随 Windows 的深色 / 浅色模式自动切换配色。", "Automatically switches between dark and light themes with Windows."),
                matchSystemToggle)));

        var cards = new Grid { ColumnSpacing = 12, RowSpacing = 12 };
        var cardViews = new List<Border>(Palette.All.Count);
        foreach (var sample in Palette.All)
        {
            var card = ThemeCard(sample);
            cardViews.Add(card);
            cards.Children.Add(card);
        }
        var currentColumns = 0;
        void LayoutCards(double width)
        {
            var columns = width >= 460 ? 3 : 2;
            if (columns == currentColumns) return;
            currentColumns = columns;
            cards.ColumnDefinitions.Clear();
            cards.RowDefinitions.Clear();
            for (var column = 0; column < columns; column++)
            {
                cards.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            }
            var rows = (cardViews.Count + columns - 1) / columns;
            for (var row = 0; row < rows; row++)
            {
                cards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            }
            for (var index = 0; index < cardViews.Count; index++)
            {
                Grid.SetRow(cardViews[index], index / columns);
                Grid.SetColumn(cardViews[index], index % columns);
            }
        }
        LayoutCards(0);
        cards.SizeChanged += (_, args) => LayoutCards(args.NewSize.Width);

        var group = new StackPanel { Spacing = 7 };
        group.Children.Add(GroupTitle(L("配色", "Theme")));
        group.Children.Add(cards);
        group.Children.Add(Footnote(theme == AppTheme.System
            ? L("跟随系统时，选择配色会关闭跟随。", "Choosing a theme turns off Match System Appearance.")
            : L("选择后面板和设置窗口立即切换。", "Panels and Settings update immediately.")));
        page.Children.Add(group);

        if (_palette.SupportsTranslucency)
        {
            var solidity = _palette.SurfaceSolidity;
            var slider = new Slider
            {
                Minimum = 0,
                Maximum = 100,
                StepFrequency = 5,
                SmallChange = 5,
                LargeChange = 20,
                Width = 150,
                Value = Math.Round(solidity * 100),
                VerticalAlignment = VerticalAlignment.Center,
            };
            AutomationProperties.SetName(slider, L("不透明度", "Opacity"));
            slider.ValueChanged += (_, e) =>
            {
                if (_updatingOpacitySlider) return;
                var stepped = ThemeSurfaceOpacity.Step(e.NewValue / 100.0);
                if (Math.Abs(stepped - _settings.Current.CurrentSurfaceSolidity) > 1e-6)
                {
                    _settings.Update(s => s with { ThemeSurfaceSolidity = s.ThemeSurfaceSolidity.With(s.Theme, stepped) });
                }
            };
            var valueLabel = Label(FormatOpacitySolidity(solidity), 11, _palette.TextMuted, FontWeights.Medium);
            valueLabel.MinWidth = 58;
            valueLabel.VerticalAlignment = VerticalAlignment.Center;
            valueLabel.TextAlignment = TextAlignment.Right;

            var resetButton = IconButton(_palette, Icons.Refresh, L("恢复主题原样", "Reset"), () =>
                DispatcherQueue.TryEnqueue(() =>
                {
                    if (!_closed) _settings.Update(s => s with { ThemeSurfaceSolidity = s.ThemeSurfaceSolidity.With(s.Theme, 0) });
                }));
            AutomationProperties.SetName(resetButton, L("恢复主题原样", "Reset"));
            resetButton.Opacity = solidity > 0 ? 1 : 0.42;
            resetButton.IsHitTestVisible = solidity > 0;

            _opacitySlider = slider;
            _opacityValueLabel = valueLabel;
            _opacityResetButton = resetButton;

            var control = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            control.Children.Add(slider);
            control.Children.Add(valueLabel);
            control.Children.Add(resetButton);

            page.Children.Add(Group(L("不透明度", "Opacity"), null,
                Row(
                    L("不透明度", "Opacity"),
                    L("卡片和工具条透出桌面看不清时，往右调实。只影响当前主题。", "Increase opacity if cards or toolbars blend into the desktop. Applies only to this theme."),
                    control)));
        }
    }

    private static string FormatOpacitySolidity(double solidity) =>
        solidity <= 0
            ? L("主题原样", "Theme Default")
            : L($"调实 {(int)Math.Round(solidity * 100)}%", $"+{(int)Math.Round(solidity * 100)}%");

    /// <summary>主题卡片：三个色块 + 勾选徽章 + 名称 + 预览条；选中时用强调色描边。</summary>
    private Border ThemeCard(Palette sample)
    {
        var selected = _palette.ThemeId == sample.ThemeId;
        var swatchCorner = Math.Min(4, sample.ControlCorner);
        var swatches = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        foreach (var color in new[] { sample.Accent, sample.AccentSecondary, sample.BgHighlight })
        {
            swatches.Children.Add(new Border
            {
                Width = 14,
                Height = 14,
                CornerRadius = new CornerRadius(swatchCorner),
                Background = Palette.Brush(color),
                BorderBrush = Palette.Brush(sample.Border),
                BorderThickness = new Thickness(1),
            });
        }

        var badge = new Border
        {
            Width = 20,
            Height = 20,
            CornerRadius = new CornerRadius(Math.Min(6, sample.ControlCorner)),
            Background = Palette.Brush(selected ? sample.Accent : sample.BgHighlight),
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Right,
            Child = selected
                ? Glyph(Icons.Check, 10, sample.AccentForeground)
                : new Ellipse { Width = 5, Height = 5, Fill = Palette.Brush(sample.TextDim) },
        };
        var topRow = new Grid();
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topRow.Children.Add(swatches);
        Grid.SetColumn(badge, 1);
        topRow.Children.Add(badge);

        var nameLabel = Label(sample.DisplayName, 14, sample.TextPrimary, FontWeights.SemiBold);
        if (sample.UsesMonospaceLabels) nameLabel.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        var codeLabel = Label(sample.Code, 10, sample.TextMuted, FontWeights.Medium);
        codeLabel.VerticalAlignment = VerticalAlignment.Bottom;
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        title.Children.Add(nameLabel);
        title.Children.Add(codeLabel);

        var stripCorner = Math.Min(2, sample.ControlCorner);
        var preview = new Grid { Height = 4, ColumnSpacing = 4 };
        preview.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(24) });
        preview.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        preview.Children.Add(new Border
        {
            Height = 4,
            CornerRadius = new CornerRadius(stripCorner),
            Background = Palette.Brush(sample.Accent),
        });
        var strip = new Border
        {
            Height = 4,
            CornerRadius = new CornerRadius(stripCorner),
            Background = Palette.Brush(sample.BgHighlight),
        };
        Grid.SetColumn(strip, 1);
        preview.Children.Add(strip);

        var content = new StackPanel { Spacing = 8 };
        content.Children.Add(topRow);
        content.Children.Add(title);
        content.Children.Add(preview);
        var card = new Border
        {
            MinHeight = 78,
            Padding = new Thickness(10),
            CornerRadius = new CornerRadius(sample.CardCorner),
            Background = sample.UsesWindowAcrylic
                ? Palette.GlassWindowBackdropBrush(sample, hasNativeAcrylic: false)
                : Palette.Brush(sample.BgBase),
            BorderBrush = selected ? Palette.Brush(sample.Accent) : Palette.CardBorderBrush(sample, false, false),
            BorderThickness = new Thickness(selected ? sample.SelectionBorderWidth : 1),
            Child = content,
        };
        AutomationProperties.SetName(card, sample.DisplayName);
        card.Tapped += (_, _) =>
        {
            // 延后到下一次消息循环再切主题，避免在 Tapped 冒泡期间销毁被点击的卡片与父容器。
            DispatcherQueue.TryEnqueue(() =>
            {
                if (!_closed) _settings.Update(s => s with { Theme = sample.ThemeId });
            });
        };
        return card;
    }

    private void BuildStorage(StackPanel page)
    {
        var limits = _settings.Current.HistoryLimits;
        _usage = Label("", 13, _palette.TextPrimary, FontWeights.Medium);
        _usage.TextWrapping = TextWrapping.Wrap;
        UpdateUsage();
        var usageCard = Card(new Border { Padding = new Thickness(14, 12, 14, 12), Child = _usage });
        var usageGroup = new StackPanel { Spacing = 7 };
        usageGroup.Children.Add(GroupTitle(L("当前用量", "Current Usage")));
        usageGroup.Children.Add(usageCard);
        page.Children.Add(usageGroup);

        var retention = Number(limits.RetentionDays, 0, 3_650);
        var count = Number(limits.MaximumRecordCount, 1, 100_000);
        var textItem = Number(limits.MaximumTextItemBytes / MB, 1, 64);
        var textTotal = Number(limits.MaximumTotalTextBytes / MB, 16, 16_384);
        var imageItem = Number(limits.MaximumImageBytes / MB, 1, 512);
        var imagePixels = Number(limits.MaximumImagePixels / 1_000_000, 1, 250);
        var imageTotal = Number(limits.MaximumImageDiskBytes / (1024 * MB), 1, 1_024);
        page.Children.Add(Group(L("历史预算", "History Limits"), L("超出预算时从最旧的记录开始清理。", "Oldest items are pruned first when limits are exceeded."),
            Row(L("历史记录上限（条）", "Max History Items"), null, count),
            Row(L("单条文本上限（MB）", "Max Single Text Size (MB)"), null, textItem),
            Row(L("文本总量上限（MB）", "Max Total Text Size (MB)"), null, textTotal),
            Row(L("单张图片上限（MB）", "Max Single Image Size (MB)"), null, imageItem),
            Row(L("单张图片像素上限（百万像素）", "Max Image Pixels (MP)"), L("超过的图片（例如超长截图）不保存到历史，避免占用大量内存。", "Larger images (e.g., very long screenshots) are skipped to avoid high memory usage."), imagePixels),
            Row(L("图片磁盘总量（GB）", "Max Image Disk Usage (GB)"), null, imageTotal),
            Row(L("历史保留时间（天）", "Retention Period (Days)"), L("超过天数的记录会被清理；填 0 表示永久保留。", "Older items are pruned automatically; set 0 to keep forever."), retention)));

        var status = Label("", 12, _palette.TextMuted, FontWeights.SemiBold);
        status.TextWrapping = TextWrapping.Wrap;
        status.VerticalAlignment = VerticalAlignment.Center;
        var reset = ActionButton(L("恢复默认值", "Reset"), accent: false, () =>
        {
            var defaults = ClipboardHistoryLimits.Default;
            retention.Value = defaults.RetentionDays;
            count.Value = defaults.MaximumRecordCount;
            textItem.Value = defaults.MaximumTextItemBytes / MB;
            textTotal.Value = defaults.MaximumTotalTextBytes / MB;
            imageItem.Value = defaults.MaximumImageBytes / MB;
            imagePixels.Value = defaults.MaximumImagePixels / 1_000_000;
            imageTotal.Value = defaults.MaximumImageDiskBytes / (1024 * MB);
        });
        var apply = ActionButton(L("应用预算", "Apply"), accent: true, () =>
        {
            if (!double.IsFinite(retention.Value) || !double.IsFinite(count.Value) ||
                !double.IsFinite(textItem.Value) || !double.IsFinite(textTotal.Value) ||
                !double.IsFinite(imageItem.Value) || !double.IsFinite(imagePixels.Value) ||
                !double.IsFinite(imageTotal.Value))
            {
                status.Text = L("请输入有效的数字。", "Please enter valid numbers.");
                status.Foreground = Palette.Brush(_palette.Danger);
                return;
            }
            var next = new ClipboardHistoryLimits
            {
                RetentionDays = (int)retention.Value,
                MaximumRecordCount = (int)count.Value,
                MaximumTextItemBytes = (int)(textItem.Value * MB),
                MaximumTotalTextBytes = (long)textTotal.Value * MB,
                MaximumImageBytes = (long)imageItem.Value * MB,
                MaximumImageDiskBytes = (long)imageTotal.Value * 1024 * MB,
                MaximumImagePixels = (long)imagePixels.Value * 1_000_000,
            };
            if (next.ValidationError() is { } error)
            {
                status.Text = error;
                status.Foreground = Palette.Brush(_palette.Danger);
                return;
            }
            var result = _settings.Update(s => s with { HistoryLimits = next });
            UpdateUsage();
            status.Text = result.RecordCount == 0
                ? L("已保存。", "Saved.")
                : L($"已保存，按“{result.Reason}”清理了 {result.RecordCount} 条记录。", $"Saved. Pruned {result.RecordCount} items ({result.Reason}).");
            status.Foreground = Palette.Brush(_palette.Success);
        });
        var actions = new Grid { ColumnSpacing = 8 };
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actions.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(reset, 1);
        Grid.SetColumn(apply, 2);
        actions.Children.Add(status);
        actions.Children.Add(reset);
        actions.Children.Add(apply);
        page.Children.Add(actions);

        // 数据位置：Windows 用户常希望数据不占 C 盘。移动在重启后、打开数据库之前进行。
        var openData = OpenFolderButton(_paths.Root);
        var changeData = ActionButton(L("更改…", "Change…"), accent: false, ChangeDataLocation);
        var dataButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        dataButtons.Children.Add(openData);
        dataButtons.Children.Add(changeData);
        page.Children.Add(Group(L("数据位置", "Data Location"), L("历史记录、图片、待办、二维码、设置和日志都保存在这个文件夹。更改后 PastePlus 会重启并把现有数据移过去。", "History, images, todos, QR codes, settings, and logs are stored here. PastePlus will restart to move existing data."),
            Row(L("当前位置", "Current Folder"), _paths.Root, dataButtons)));

        // 清空历史（mac 0.18.11）：确认框与历史面板的删除确认相同，默认保留收藏、焦点在取消。
        var clearStatus = Label("", 12, _palette.TextMuted, FontWeights.SemiBold);
        clearStatus.TextWrapping = TextWrapping.Wrap;
        clearStatus.Margin = new Thickness(4, 0, 4, 0);
        clearStatus.Visibility = Visibility.Collapsed;
        page.Children.Add(Group(L("清空", "Clear Data"), null,
            Row(L("清空历史记录", "Clear History"), L("删除剪贴板历史和对应的图片，可选择是否保留收藏；待办和二维码不受影响。", "Removes clipboard history and image files (optionally keeping starred items). Todos and QR codes are untouched."),
                ActionButton(L("清空历史…", "Clear…"), accent: false, () => ShowClearHistoryConfirmation(clearStatus)))));
        page.Children.Add(clearStatus);
    }

    private void ShowClearHistoryConfirmation(TextBlock status)
    {
        if (_clearDialog is not null) return;
        var state = new HistoryDeleteConfirmation(HistoryFilter.All, favorites: false, L("全部", "All"));
        _clearDialog = new DeleteConfirmationView(_palette, state, _history.CountRecords, async deletion =>
        {
            CloseClearHistoryConfirmation();
            status.Visibility = Visibility.Visible;
            try
            {
                var removed = await Task.Run(() => _history.DeleteRecords(deletion));
                status.Text = removed > 0
                    ? L($"已清空 {removed} 条记录。", $"Cleared {removed} items.")
                    : L("没有可清空的记录。", "No items to clear.");
                status.Foreground = Palette.Brush(_palette.Success);
                UpdateUsage();
            }
            catch (Exception error)
            {
                Log.Error("清空历史失败", error);
                status.Text = L("清空失败，请检查磁盘空间和文件权限。", "Failed to clear history. Check disk space and file permissions.");
                status.Foreground = Palette.Brush(_palette.Danger);
            }
        }, CloseClearHistoryConfirmation, withScrim: true);
        Grid.SetColumnSpan(_clearDialog.Element, 3);
        _root.Children.Add(_clearDialog.Element);
    }

    private void CloseClearHistoryConfirmation()
    {
        if (_clearDialog is null) return;
        _root.Children.Remove(_clearDialog.Element);
        _clearDialog = null;
    }

    private async void UpdateUsage()
    {
        if (_closed || _usage is not { } target) return; // 当前不在“历史与存储”页
        try
        {
            var usage = await Task.Run(() => _history.Usage());
            if (_closed || !ReferenceEquals(_usage, target)) return;
            target.Text = L(
                $"当前共 {usage.RecordCount} 条记录，文本 {ClipboardRecordFactory.FormatBytes(usage.TextBytes)}，图片 {usage.ImageRecordCount} 张、{ClipboardRecordFactory.FormatBytes(usage.ImageBytes)}。",
                $"{usage.RecordCount} items total · Text {ClipboardRecordFactory.FormatBytes(usage.TextBytes)} · {usage.ImageRecordCount} images ({ClipboardRecordFactory.FormatBytes(usage.ImageBytes)}).");
        }
        catch (Exception error)
        {
            Log.Error("读取历史用量失败", error);
        }
    }

    private void BuildHotKeys(StackPanel page)
    {
        var status = Label("", 12, _palette.TextMuted, FontWeights.SemiBold);
        status.TextWrapping = TextWrapping.Wrap;
        status.Margin = new Thickness(4, 0, 4, 0);
        status.Visibility = Visibility.Collapsed;
        var openTodoRowHost = new Border();
        void RefreshOpenTodoRow() => openTodoRowHost.Child = BuildOpenTodoInHistoryRow(_settings.Current, inShortcutsPage: true);
        RefreshOpenTodoRow();

        // 与 mac 相同：后设置的生效，同一组合键原来所在的位置自动清空；截图快捷键不能被占用。
        FrameworkElement Box(HotKeySlot slot, bool plainKeys = false)
        {
            var box = new HotKeyBox(HotKeyAssignment.Get(_settings.Current, slot), plainKeys);
            box.Changed += (_, key) =>
            {
                var result = HotKeyAssignment.Assign(_settings.Current, slot, key);
                if (result.BlockedBy is { } blocker)
                {
                    box.SetValue(HotKeyAssignment.Get(_settings.Current, slot));
                    ShowStatus(L($"{key} 已用作「{blocker.Title}」快捷键，不能重复使用。", $"{key} is already assigned to {blocker.Title} and cannot be reused."), _palette.Danger);
                    return;
                }
                _settings.Update(_ => result.Settings);
                if (result.Cleared.Count == 0)
                {
                    status.Visibility = Visibility.Collapsed;
                    if (slot == HotKeySlot.Todo) RefreshOpenTodoRow();
                    return;
                }
                var titles = string.Join(L("、", ", "), result.Cleared.Select(other => L($"「{HotKeyAssignment.Title(_settings.Current, other)}」", HotKeyAssignment.Title(_settings.Current, other))));
                _hotKeyStatus = L($"{key} 改给了「{slot.Title}」，已清除{titles}上的相同快捷键。", $"Assigned {key} to {slot.Title} and cleared it from {titles}.");
                _hotKeyStatusColor = _palette.Warning;
                ShowSection(_section); // 刷新被清空的那几行
            };
            return box.Element;
        }
        void ShowStatus(string text, Windows.UI.Color color)
        {
            _hotKeyStatus = text;
            _hotKeyStatusColor = color;
            status.Text = text;
            status.Foreground = Palette.Brush(color);
            status.Visibility = Visibility.Visible;
        }
        if (_hotKeyStatus is { } pending)
        {
            status.Text = pending;
            status.Foreground = Palette.Brush(_hotKeyStatusColor);
            status.Visibility = Visibility.Visible;
            _hotKeyStatus = null;
        }
        page.Children.Add(Group(L("全局快捷键", "Global Shortcuts"), L("在任何应用中都可以使用。点击输入框后按下新的组合键；Backspace 清除，Esc 取消。F1–F24 可以单独作为快捷键。", "Works in any app. Click a box and press a new key combination; Backspace to clear, Esc to cancel. F1–F24 can be used alone."),
            Row(L("打开历史面板", "Open History"), null, Box(HotKeySlot.History)),
            Row(L("待办", "Todos"), null, Box(HotKeySlot.Todo)),
            openTodoRowHost,
            Row(L("拼图", "Collage"), null, Box(HotKeySlot.Collage)),
            Row(L("区域截图", "Screenshot"), null, Box(HotKeySlot.Screenshot)),
            Row(L("识别文字", "OCR"), L("截图后直接识别选区里的文字。", "Capture a region and recognize text immediately."), Box(HotKeySlot.Ocr))));
        page.Children.Add(Group(L("面板内快捷键", "In-Panel Shortcuts"), L("只在历史面板或截图标注时生效，可以是单独的按键。", "Active inside the history panel or screenshot annotation; single keys are allowed."),
            Row(L("钉到屏幕", "Pin to Screen"), L("把截图或历史记录钉在屏幕上。", "Pin a screenshot or history item above other windows."), Box(HotKeySlot.Pin, plainKeys: true)),
            Row(L("收藏／取消收藏", "Star / Unstar"), L("在历史面板中切换选中记录的收藏状态。", "Toggle star status for the selected item in history."), Box(HotKeySlot.Favorite, plainKeys: true)),
            Row(L("复制", "Copy"), L("复制选中的记录或截图。", "Copy the selected item or screenshot."), Box(HotKeySlot.Copy, plainKeys: true)),
            Row(L("上一截图区域", "Prev Region"), L("截图时切换到之前记住的选区。", "Cycle back to a previously captured region."), Box(HotKeySlot.PreviousRegion, plainKeys: true)),
            Row(L("下一截图区域", "Next Region"), null, Box(HotKeySlot.NextRegion, plainKeys: true))));
        page.Children.Add(status);

        page.Children.Add(Group(L("历史面板内的固定按键", "Built-in History Controls"), null,
            ShortcutRow(L("粘贴选中的记录", "Paste selected item"), L("Enter / 双击", "Enter / Double-click")),
            ShortcutRow(L("选择上一条 / 下一条", "Select previous / next"), "← → / ↑ ↓"),
            ShortcutRow(L("搜索", "Search"), "Ctrl+F"),
            ShortcutRow(L("切换筛选", "Switch filter"), "Tab / Ctrl+1–7"),
            ShortcutRow(L("删除选中的记录", "Delete selected item"), "Shift+Delete / Ctrl+Backspace"),
            ShortcutRow(L("清空搜索 / 关闭面板", "Clear search / Close panel"), "Esc")));
    }

    private string? _hotKeyStatus;
    private Windows.UI.Color _hotKeyStatusColor;

    private void BuildScreenshot(StackPanel page)
    {
        var current = _settings.Current;
        var radius = Number((long)current.ScreenshotOutputRadius, 0, 200);
        var padding = Number(current.ScreenshotPadding, 0, 120);
        radius.ValueChanged += (_, _) => { if (double.IsFinite(radius.Value)) _settings.Update(settings => settings with { ScreenshotOutputRadius = radius.Value }); };
        padding.ValueChanged += (_, _) => { if (double.IsFinite(padding.Value)) _settings.Update(settings => settings with { ScreenshotPadding = (int)padding.Value }); };
        page.Children.Add(Group(L("输出样式", "Output Style"), L("复制、保存共用；钉图仅保留圆角，不保留外边距，改用主题色阴影。", "Applies to copy and save; pins keep corner radius without outer padding and use a tinted shadow."),
            Row(L("圆角", "Corner Radius"), null, radius), Row(L("外边距", "Padding"), null, padding),
            Row(L("阴影", "Shadow"), null, Toggle(current.ScreenshotShadow, value => _settings.Update(settings => settings with { ScreenshotShadow = value }))),
            Row(L("边距背景", "Padding Background"), null, Segmented([L("透明", "Transparent"), L("白色", "White"), L("深色", "Dark")], current.ScreenshotBackground == 0 ? 0 : current.ScreenshotBackground == 0xFFFFFFFF ? 1 : 2,
                index => _settings.Update(settings => settings with { ScreenshotBackground = index switch { 1 => 0xFFFFFFFF, 2 => 0xFF14141A, _ => 0u } })))));

        var initialDelay = CaptureElementPolicy.ClampSnapDelayMs(current.ScreenshotElementSnapDelayMs);
        var delaySlider = new Slider
        {
            Minimum = CaptureElementPolicy.MinimumSnapDelayMs,
            Maximum = CaptureElementPolicy.MaximumSnapDelayMs,
            StepFrequency = CaptureElementPolicy.SnapDelayStepMs,
            TickFrequency = CaptureElementPolicy.SnapDelayStepMs,
            Width = 150,
            Value = initialDelay,
            IsThumbToolTipEnabled = false,
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetName(delaySlider, L("元素吸附延迟", "Element Snap Delay"));
        var delayLabel = new TextBlock
        {
            Text = $"{initialDelay} ms",
            FontSize = 11,
            FontFamily = new FontFamily("Cascadia Mono, Consolas"),
            Foreground = Palette.Brush(_palette.TextSecondary),
            MinWidth = 48,
            TextAlignment = TextAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var resetDelay = IconButton(_palette, Icons.Refresh,
            L($"恢复默认（{CaptureElementPolicy.DefaultSnapDelayMs} ms，即时吸附）", $"Reset to default ({CaptureElementPolicy.DefaultSnapDelayMs} ms, instant)"), () =>
        {
            delaySlider.Value = CaptureElementPolicy.DefaultSnapDelayMs;
        });
        void SyncResetDelay(int ms)
        {
            var isDefault = ms == CaptureElementPolicy.DefaultSnapDelayMs;
            resetDelay.Opacity = isDefault ? 0.42 : 1;
            resetDelay.IsHitTestVisible = !isDefault;
        }
        SyncResetDelay(initialDelay);
        delaySlider.ValueChanged += (_, args) =>
        {
            if (!double.IsFinite(args.NewValue)) return;
            var snapped = CaptureElementPolicy.ClampSnapDelayMs((int)Math.Round(args.NewValue / CaptureElementPolicy.SnapDelayStepMs) * CaptureElementPolicy.SnapDelayStepMs);
            delayLabel.Text = $"{snapped} ms";
            SyncResetDelay(snapped);
            _settings.Update(settings => settings with { ScreenshotElementSnapDelayMs = snapped });
        };
        var delayControls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        delayControls.Children.Add(delaySlider);
        delayControls.Children.Add(delayLabel);
        delayControls.Children.Add(resetDelay);
        page.Children.Add(Group(L("选区与吸附", "Selection & Snapping"), L("0 ms 为即时吸附；调大后，指针停留这段时间才识别更细的控件（窗口切换始终即时）。滚动鼠标滚轮可逐级放大或缩小吸附范围。", "0 ms snaps instantly; larger values wait this long before detecting finer controls (window changes stay instant). Scroll the mouse wheel to step up or down the snap hierarchy."),
            Row(L("元素吸附延迟", "Element Snap Delay"), null, delayControls)));
        page.Children.Add(Group(L("标注与记忆", "Annotations & Memory"), null,
            Row(L("编号自动重排", "Auto-Renumber"), L("删除中间的序号后补齐后续编号。", "Renumbers remaining badges when an earlier one is deleted."), Toggle(current.ScreenshotRenumber, value => _settings.Update(settings => settings with { ScreenshotRenumber = value }))),
            Row(L("标注序号", "Sequence Numbers"), L("文字和图形共用连续编号。", "Share sequential numbering across text and shapes."), Toggle(current.ScreenshotNumberedAnnotations, value => _settings.Update(settings => settings with { ScreenshotNumberedAnnotations = value }))),
            Row(L("记住屏幕", "Remember Screen"), L("保留最近五次画面、选区和标注；关闭立即删除。", "Keeps the last 5 captures, selections, and annotations; turning off clears them immediately."), Toggle(current.ScreenshotMemory, value =>
            {
                _settings.Update(settings => settings with { ScreenshotMemory = value });
                if (!value)
                {
                    try { Services.CaptureMemory.Clear(); }
                    catch (Exception error) { Log.Error("清理截图记忆失败", error); }
                }
            }))));
        page.Children.Add(Footnote(L(
            "圆角、外边距和阴影也可以在截图工具条里直接调。截图工具条提供取色、文字识别、长截图和录屏；OCR 需要安装 Windows 对应语言组件。翻译由你配置 API 并主动发起。",
            "Corner radius, padding, and shadow can also be adjusted in the screenshot toolbar, alongside color picker, OCR, scrolling capture, and screen recording. OCR uses installed Windows language packs; translation runs only when you configure an API and invoke it.")));
    }

    private void BuildDiagnostics(StackPanel page)
    {
        page.Children.Add(Group(L("日志与数据", "Logs & Data"), null,
            Row(L("发送反馈", "Send Feedback"), L("用默认邮件应用给开发者写信，并打开日志文件夹，把日志拖进邮件即可。", "Opens your default email app and the logs folder so you can drag logs into the email."), ActionButton(L("发送反馈", "Send"), accent: false, SendFeedback)),
            Row(L("诊断日志", "Diagnostic Logs"), L("遇到问题时把这里的日志发给开发者。", "Share these logs when reporting an issue."), OpenFolderButton(_paths.Logs)),
            Row(L("数据目录", "Data Directory"), _paths.Root, OpenFolderButton(_paths.Root))));
    }

    // ───────────── 设置卡片 ─────────────

    /// <summary>一组设置：卡片外上方是组标题，卡片里是若干行，行间有细分隔线，卡片外下方是可选脚注。</summary>
    private StackPanel Group(string title, string? footnote, params FrameworkElement[] rows)
    {
        var list = new StackPanel();
        for (var i = 0; i < rows.Length; i++)
        {
            if (i > 0) list.Children.Add(new Border { Height = 1, Margin = new Thickness(14, 0, 0, 0), Background = Palette.Brush(_palette.BorderSubtle) });
            list.Children.Add(rows[i]);
        }
        var group = new StackPanel { Spacing = 7 };
        group.Children.Add(GroupTitle(title));
        group.Children.Add(Card(list));
        if (footnote is not null) group.Children.Add(Footnote(footnote));
        return group;
    }

    private Border Card(UIElement content) => new()
    {
        CornerRadius = new CornerRadius(_palette.CardCorner),
        Background = Palette.Brush(_palette.BgElevated),
        BorderBrush = Palette.Brush(_palette.BorderSubtle),
        BorderThickness = new Thickness(1),
        Child = content,
    };

    private TextBlock GroupTitle(string title)
    {
        var label = Label(title, 12, _palette.TextSecondary, FontWeights.SemiBold);
        label.Margin = new Thickness(4, 0, 4, 0);
        return label;
    }

    private TextBlock Footnote(string text)
    {
        var label = Label(text, 11, _palette.TextMuted);
        label.TextWrapping = TextWrapping.Wrap;
        label.Margin = new Thickness(4, 0, 4, 0);
        return label;
    }

    /// <summary>一行设置：左边标题和说明，右边控件。</summary>
    private Grid Row(string title, string? description, FrameworkElement control)
    {
        var text = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        text.Children.Add(Label(title, 13, _palette.TextPrimary, FontWeights.Medium));
        if (description is not null)
        {
            var detail = Label(description, 11, _palette.TextMuted, FontWeights.Medium);
            detail.TextWrapping = TextWrapping.Wrap;
            text.Children.Add(detail);
        }
        var row = new Grid { ColumnSpacing = 16, MinHeight = 46, Padding = new Thickness(14, 9, 14, 9) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        control.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(control, 1);
        row.Children.Add(text);
        row.Children.Add(control);
        return row;
    }

    private Grid ShortcutRow(string title, string keys)
    {
        var chip = new Border
        {
            Padding = new Thickness(8, 3, 8, 3),
            CornerRadius = new CornerRadius(Math.Min(6, _palette.ControlCorner)),
            Background = Palette.Brush(_palette.BgHighlight),
            BorderBrush = Palette.Brush(_palette.BorderSubtle),
            BorderThickness = new Thickness(1),
            Child = Label(keys, 11, _palette.TextSecondary, FontWeights.SemiBold),
        };
        return Row(title, null, chip);
    }

    /// <summary>
    /// 分段选择（mac 版 SettingsSegmentedPicker）：外框 bgHighlight、圆角跟随 ControlCorner；每段 11pt semibold，
    /// 选中段 bgElevated 底、accent@0.38 描边。
    /// </summary>
    private Border Segmented(string[] titles, int selected, Action<int> changed)
    {
        var segments = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var items = new List<Button>();
        var outerCorner = _palette.ControlCorner;
        var innerCorner = Math.Max(0, outerCorner - 2);
        void Paint()
        {
            for (var i = 0; i < items.Count; i++)
            {
                var on = i == selected;
                items[i].Background = Palette.Brush(on ? _palette.BgElevated : Color.FromArgb(0, 0, 0, 0));
                items[i].BorderBrush = Palette.Brush(on ? Palette.Alpha(_palette.Accent, 0.38) : Color.FromArgb(0, 0, 0, 0));
                items[i].Foreground = Palette.Brush(on ? _palette.TextPrimary : _palette.TextMuted);
            }
        }
        for (var i = 0; i < titles.Length; i++)
        {
            var index = i;
            var item = new Button
            {
                MinWidth = 56,
                Height = 24,
                Padding = new Thickness(11, 0, 11, 0),
                CornerRadius = new CornerRadius(innerCorner),
                BorderThickness = new Thickness(1),
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Content = SingleLineContent(titles[i]),
            };
            item.Click += (_, _) =>
            {
                if (selected == index) return;
                selected = index;
                Paint();
                changed(index);
            };
            items.Add(item);
            segments.Children.Add(item);
        }
        Paint();
        return new Border
        {
            Padding = new Thickness(2),
            CornerRadius = new CornerRadius(outerCorner),
            Background = Palette.Brush(_palette.BgHighlight),
            BorderBrush = Palette.Brush(_palette.BorderSubtle),
            BorderThickness = new Thickness(1),
            Child = segments,
        };
    }

    private static ToggleSwitch Toggle(bool value, Action<bool> changed)
    {
        // 不显示“开 / 关”文字，只留开关本身。
        var toggle = new ToggleSwitch { IsOn = value, OnContent = "", OffContent = "", MinWidth = 0 };
        toggle.Toggled += (_, _) => changed(toggle.IsOn);
        return toggle;
    }

    private static NumberBox Number(long value, long minimum, long maximum) => new()
    {
        Value = value,
        Minimum = minimum,
        Maximum = maximum,
        Width = 150,
        SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline,
        SmallChange = 1,
    };

    /// <summary>按钮：普通为 bgHighlight 底 + border 描边；强调为 accent 底。</summary>
    private Button ActionButton(string text, bool accent, Action action)
    {
        var button = new Button
        {
            Content = SingleLineContent(text),
            MinHeight = 32,
            Padding = new Thickness(12, 0, 12, 0),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            CornerRadius = new CornerRadius(_palette.ControlCorner),
            BorderThickness = new Thickness(1),
        };
        // 轻量样式：按钮模板在悬停、按下时会换用这些资源，直接设 Background 会在悬停时被系统颜色覆盖。
        var background = accent ? _palette.Accent : _palette.BgHighlight;
        var hover = accent ? Palette.Alpha(_palette.Accent, 0.88) : _palette.BgHover;
        var foreground = Palette.Brush(accent ? _palette.AccentForeground : _palette.TextPrimary);
        var border = Palette.Brush(accent ? Palette.Alpha(_palette.Accent, 0.72) : _palette.Border);
        button.Resources["ButtonBackground"] = Palette.Brush(background);
        button.Resources["ButtonBackgroundPointerOver"] = Palette.Brush(hover);
        button.Resources["ButtonBackgroundPressed"] = Palette.Brush(hover, 0.82);
        button.Resources["ButtonBackgroundDisabled"] = Palette.Brush(background, 0.42);
        foreach (var state in new[] { "", "PointerOver", "Pressed" })
        {
            button.Resources["ButtonForeground" + state] = foreground;
            button.Resources["ButtonBorderBrush" + state] = border;
        }
        button.Click += (_, _) => action();
        return button;
    }

    /// <summary>mailto 不能附带文件：打开邮件草稿，同时在资源管理器里打开日志文件夹（mac 在非 Mail 客户端时也是这样）。</summary>
    private async void SendFeedback()
    {
        try
        {
            var version = AppInfo.VersionLabel;
            var uri = FeedbackMail.MailtoUri(FeedbackMail.Subject(version), FeedbackMail.Body(version, Environment.OSVersion.Version.ToString()));
            Directory.CreateDirectory(_paths.Logs);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{_paths.Logs}\"") { UseShellExecute = true });
            if (!await Windows.System.Launcher.LaunchUriAsync(uri)) Log.Warn("没有可用的邮件应用");
        }
        catch (Exception error)
        {
            Log.Error("打开反馈邮件失败", error);
        }
    }

    private void ChangeDataLocation()
    {
        string? picked;
        try
        {
            picked = FolderDialog.Choose(Hwnd, L("选择数据位置", "Choose Data Folder"), System.IO.Path.GetDirectoryName(_paths.Root));
        }
        catch (Exception error)
        {
            Log.Error("打开文件夹选择框失败", error);
            MessageBoxes.Error(Hwnd, "PastePlus", L($"无法打开文件夹选择框：{error.Message}", $"Unable to open folder picker: {error.Message}"));
            return;
        }
        if (picked is null) return;

        var target = FolderLocations.Resolve(picked, FolderLocations.DataFolderName);
        if (FolderLocations.MoveProblem(_paths.Root, target) is { } problem)
        {
            MessageBoxes.Warn(Hwnd, L("无法使用这个位置", "Cannot Use This Folder"), problem);
            return;
        }
        if (!FolderLocations.CanWrite(target, out var reason))
        {
            MessageBoxes.Warn(Hwnd, L("无法使用这个位置", "Cannot Use This Folder"), L($"没有写入 {target} 的权限（{reason}）。请换一个文件夹，不要选 Program Files 等系统目录。", $"No write permission for {target} ({reason}). Choose another folder outside protected system directories."));
            return;
        }
        if (!MessageBoxes.Confirm(Hwnd, L("更改数据位置", "Change Data Location"),
                L($"PastePlus 会重启，并把现有数据移动到：\n{target}\n\n移动完成后原来的文件夹会被删除。数据较多时需要等一会儿，期间请不要关机。",
                  $"PastePlus will restart and move existing data to:\n{target}\n\nThe old folder will be removed after moving. Please do not shut down while moving.")))
            return;
        Log.Info($"请求把数据移动到 {target}");
        _moveData(target);
    }

    private Button OpenFolderButton(string path) => ActionButton(L("打开", "Open"), accent: false, () =>
    {
        try
        {
            Directory.CreateDirectory(path);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{path}\"") { UseShellExecute = true });
        }
        catch (Exception error)
        {
            Log.Error("打开目录失败", error);
        }
    });

    private static Color Rgb(uint rgb) => Color.FromArgb(0xFF, (byte)(rgb >> 16), (byte)(rgb >> 8), (byte)rgb);
}
