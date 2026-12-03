using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using Windows.UI;
using Windows.UI.Text;

namespace PastePlus.App.Views;

/// <summary>
/// 面板和设置窗口共用的小控件，外观对应 mac 版 PanelComponents：图标按钮、筛选胶囊、状态胶囊。
/// 都用 Border 拼出来，悬停、选中状态由代码切换颜色，不依赖 XAML 模板。
/// </summary>
internal static class PanelControls
{
    /// <summary>Segoe Fluent Icons 字形，对应 mac 版用到的 Lucide 图标。</summary>
    public static class Icons
    {
        public const string Refresh = "";
        public const string Search = "";
        public const string History = "";
        public const string Settings = "";
        public const string Close = "";
        public const string Text = "";
        public const string Link = "";
        public const string Image = "";
        public const string Globe = "";
        public const string Copy = "";
        public const string Paste = "";
        public const string Delete = "";
        public const string Check = "";
        public const string Warning = "";
        public const string Palette = "";
        public const string Storage = "";
        public const string Keyboard = "";
        public const string Diagnostic = "";
        public const string Folder = "";
        public const string Favorite = "";
        public const string Download = "";
        public const string Pin = "\uE718";
        public const string ChevronDown = "\uE70D"; // mac chevron.down（下拉菜单）
        public const string Record = "\uE7C8";     // mac record.circle
        public const string Undo = "\uE7A7";
        public const string Redo = "\uE7A6";
        public const string Select = "\uE8B0";
        public const string Line = "\uE738";
        public const string Rectangle = "\uE739";
        public const string Arrow = "\uE8AB";
        public const string FolderAdd = "\uE8F4";
        public const string Grid = "\uF0E2";
        public const string Edit = "\uE70F";
        public const string Stop = "\uE71A";
        public const string MultiSelect = "\uE762";
        public const string RemoveFromFolder = "\uECC9";
        public const string Unfavorite = "\uE8D9";
        public const string Save = "\uE74E";
        public const string Ocr = "\uE7C3";
    }

    /// <summary>
    /// 窗口里用到的系统控件（勾选框、开关、切换按钮、强调按钮、普通按钮、输入框、下拉框）换成主题配色：
    /// 强调色永远是 Palette.Accent，不跟随 Windows 系统强调色（DESIGN 第 0 节第 5 条）。
    /// 放在窗口根元素的 Resources 上，控件模板按轻量样式向上查找；单个控件自己设置的资源优先。
    /// </summary>
    public static void ApplySystemControlTheme(FrameworkElement root, Palette palette)
    {
        var resources = root.Resources;
        var onAccent = Palette.Brush(palette.AccentForeground);
        resources["AccentFillColorDefaultBrush"] = Palette.Brush(palette.Accent);
        resources["AccentFillColorSecondaryBrush"] = Palette.Brush(palette.Accent, 0.9);
        resources["AccentFillColorTertiaryBrush"] = Palette.Brush(palette.Accent, 0.8);
        resources["TextOnAccentFillColorPrimaryBrush"] = onAccent;
        foreach (var (state, opacity) in new[] { ("", 1.0), ("PointerOver", 0.9), ("Pressed", 0.8) })
        {
            var accent = Palette.Brush(palette.Accent, opacity);
            foreach (var kind in new[] { "Checked", "Indeterminate" })
            {
                resources["CheckBoxCheckBackgroundFill" + kind + state] = accent;
                resources["CheckBoxCheckBackgroundStroke" + kind + state] = accent;
                resources["CheckBoxCheckGlyphForeground" + kind + state] = onAccent;
            }
            resources["ToggleSwitchFillOn" + state] = accent;
            resources["ToggleSwitchStrokeOn" + state] = accent;
            resources["ToggleSwitchKnobFillOn" + state] = onAccent;
            resources["ToggleButtonBackgroundChecked" + state] = accent;
            resources["ToggleButtonForegroundChecked" + state] = onAccent;
            resources["ToggleButtonBorderBrushChecked" + state] = accent;
            resources["AccentButtonBackground" + state] = accent;
            resources["AccentButtonForeground" + state] = onAccent;
            resources["AccentButtonBorderBrush" + state] = Palette.Brush(palette.Accent, 0.72);
            resources["SliderThumbBackground" + state] = accent;
            resources["SliderTrackValueFill" + state] = accent;
            resources["SliderTrackFill" + state] = Palette.Brush(palette.Border);
            // 普通按钮：常态 bgHighlight + border，悬停 bgHover + accent@0.48，按下 PressedFill（同 IconButton）。
            resources["ButtonBackground" + state] = Palette.Brush(state switch { "PointerOver" => palette.BgHover, "Pressed" => palette.PressedFill, _ => palette.BgHighlight });
            resources["ButtonBorderBrush" + state] = state == "PointerOver" ? Palette.Brush(palette.Accent, 0.48) : Palette.Brush(palette.Border);
            resources["ButtonForeground" + state] = Palette.Brush(palette.TextPrimary);
        }
        resources["TextControlBorderBrushFocused"] = Palette.Brush(palette.Accent, 0.6);
        resources["ComboBoxItemPillFillBrush"] = Palette.Brush(palette.Accent);
    }

    /// <summary>
    /// 按主题为普通窗口配置背景材质与根底色：流光玻璃尝试启用系统 DesktopAcrylicBackdrop，
    /// 其余主题清除亚克力并回退为纯色；可选同时按 PanelCorner 切换 Windows 11 窗口圆角。
    /// </summary>
    public static void ApplyWindowBackdrop(
        Window window,
        FrameworkElement root,
        Palette palette,
        bool useElevatedRoot = false,
        bool manageWindowCorners = false)
    {
        var hasNativeAcrylic = false;
        if (palette.UsesWindowAcrylic)
        {
            try
            {
                if (DesktopAcrylicController.IsSupported())
                {
                    if (window.SystemBackdrop is not DesktopAcrylicBackdrop)
                    {
                        window.SystemBackdrop = new DesktopAcrylicBackdrop();
                    }
                    hasNativeAcrylic = true;
                }
            }
            catch
            {
                hasNativeAcrylic = false;
            }
        }
        else if (window.SystemBackdrop is DesktopAcrylicBackdrop)
        {
            try
            {
                window.SystemBackdrop = null;
            }
            catch
            {
                // 窗口关闭或系统不支持时忽略清理异常。
            }
        }

        Brush background = palette.UsesWindowAcrylic
            ? Palette.GlassWindowBackdropBrush(palette, hasNativeAcrylic, useElevatedRoot)
            : Palette.Brush(useElevatedRoot ? palette.BgElevated : palette.BgBase);
        switch (root)
        {
            case Panel panel:
                panel.Background = background;
                break;
            case Border border:
                border.Background = background;
                break;
            case Control control:
                control.Background = background;
                break;
        }

        if (manageWindowCorners)
        {
            var hwnd = Win32Interop.GetWindowFromWindowId(window.AppWindow.Id);
            WindowHelper.SetRoundedCorners(hwnd, palette.PanelCorner > 0);
        }
    }

    public static FontIcon Glyph(string glyph, double size, Color color) => new()
    {
        Glyph = glyph,
        FontSize = size,
        Foreground = Palette.Brush(color),
    };

    public static TextBlock Label(string text, double size, Color color, FontWeight? weight = null) => new()
    {
        Text = text,
        FontSize = size,
        FontWeight = weight ?? FontWeights.Normal,
        Foreground = Palette.Brush(color),
        TextWrapping = TextWrapping.NoWrap,
        TextTrimming = TextTrimming.CharacterEllipsis,
    };

    /// <summary>按钮 / 分段选项用的单行文字：不覆盖 Foreground 以继承按钮状态色，且不允许折行。</summary>
    public static TextBlock SingleLineContent(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.NoWrap,
        TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>更新单行按钮文字，保持 CharacterEllipsis 与 NoWrap。</summary>
    public static void SetButtonText(Button button, string text)
    {
        if (button.Content is TextBlock label) label.Text = text;
        else button.Content = SingleLineContent(text);
    }

    /// <summary>截图工具按钮支持 Tab、空格与屏幕阅读器，沿用面板颜色和尺寸。</summary>
    public static Button ToolButton(Palette palette, string glyph, string title, Action action)
    {
        var button = new Button
        {
            Width = 30, Height = 30, Padding = new Thickness(0), CornerRadius = new CornerRadius(palette.ControlCorner),
            Background = Palette.Brush(palette.BgHighlight), BorderBrush = Palette.Brush(palette.Border),
            Content = Glyph(glyph, 13, palette.TextSecondary),
            HorizontalContentAlignment = HorizontalAlignment.Center, VerticalContentAlignment = VerticalAlignment.Center,
        };
        ToolTipService.SetToolTip(button, title);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, title);
        button.Click += (_, _) => action();
        return button;
    }

    /// <summary>30×30 图标按钮：常态 bgHighlight + border，悬停 bgHover + accent@0.48，按下 PressedFill。</summary>
    public static Border IconButton(Palette palette, string glyph, string tooltip, Action action)
    {
        var button = new Border
        {
            Width = 30,
            Height = 30,
            CornerRadius = new CornerRadius(palette.ControlCorner),
            BorderThickness = new Thickness(1),
            Child = Glyph(glyph, 13, palette.TextSecondary),
        };
        void Paint(bool hover, bool pressed)
        {
            button.Background = Palette.Brush(pressed ? palette.PressedFill : hover ? palette.BgHover : palette.BgHighlight);
            button.BorderBrush = Palette.Brush(hover ? Palette.Alpha(palette.Accent, 0.48) : palette.Border);
        }
        Paint(false, false);
        button.PointerEntered += (_, _) => Paint(true, false);
        button.PointerExited += (_, _) => Paint(false, false);
        button.PointerPressed += (_, _) => Paint(true, true);
        button.PointerReleased += (_, _) => Paint(true, false);
        button.Tapped += (_, e) =>
        {
            e.Handled = true;
            action();
        };
        ToolTipService.SetToolTip(button, tooltip);
        return button;
    }

    /// <summary>“N 条”状态胶囊：高 28，bgHighlight 底 + border 描边，12pt semibold。</summary>
    public static (Border Chip, TextBlock Text) StatusChip(Palette palette, string glyph)
    {
        var text = Label("", 12, palette.TextSecondary, FontWeights.SemiBold);
        text.VerticalAlignment = VerticalAlignment.Center;
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        content.Children.Add(Glyph(glyph, 10, palette.TextSecondary));
        content.Children.Add(text);
        var chip = new Border
        {
            Height = 28,
            Padding = new Thickness(10, 0, 10, 0),
            CornerRadius = new CornerRadius(palette.PillCorner),
            Background = Palette.Brush(palette.BgHighlight),
            BorderBrush = Palette.Brush(palette.Border),
            BorderThickness = new Thickness(1),
            Child = content,
        };
        content.VerticalAlignment = VerticalAlignment.Center;
        return (chip, text);
    }

    /// <summary>
    /// 筛选胶囊：左侧 7×7 彩色圆点 + 12pt semibold 文字。选中时 SelectedFill 底、accent@0.54 描边，
    /// 未选中透明，悬停 bgHighlight。
    /// </summary>
    public sealed class FilterPill
    {
        private readonly Palette _palette;
        private readonly Ellipse _dot;
        private readonly TextBlock _text;
        private bool _selected;
        private bool _hover;

        /// <param name="compact">窄窗口（托盘）用：去掉类型圆点、左右 8，对应 mac PanelFilterButton 的 isCompact。</param>
        public FilterPill(Palette palette, string title, Color tint, Action selected, bool compact = false)
        {
            _palette = palette;
            _dot = new Ellipse { Width = 7, Height = 7, Fill = Palette.Brush(tint), VerticalAlignment = VerticalAlignment.Center, Visibility = compact ? Visibility.Collapsed : Visibility.Visible };
            _text = Label(title, 12, palette.TextMuted, FontWeights.SemiBold);
            _text.VerticalAlignment = VerticalAlignment.Center;
            var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
            content.Children.Add(_dot);
            content.Children.Add(_text);
            Element = new Border
            {
                Height = 28,
                Padding = new Thickness(compact ? 8 : 10, 0, compact ? 8 : 10, 0),
                CornerRadius = new CornerRadius(palette.PillCorner),
                BorderThickness = new Thickness(1),
                Child = content,
            };
            Element.PointerEntered += (_, _) => { _hover = true; Paint(); };
            Element.PointerExited += (_, _) => { _hover = false; Paint(); };
            Element.Tapped += (_, e) =>
            {
                e.Handled = true;
                selected();
            };
            Paint();
        }

        public Border Element { get; }

        public void SetSelected(bool selected)
        {
            _selected = selected;
            Paint();
        }

        private void Paint()
        {
            _dot.Opacity = _selected ? 1 : 0.55;
            _text.Foreground = Palette.Brush(_selected ? _palette.TextPrimary : _palette.TextMuted);
            Element.Background = Palette.Brush(_selected ? _palette.SelectedFill : _hover ? _palette.BgHighlight : Colors.Transparent);
            Element.BorderBrush = Palette.Brush(_selected ? Palette.Alpha(_palette.Accent, 0.54) : Colors.Transparent);
        }
    }

    /// <summary>选中项的强调竖条：粗野主义纯色、赛博朋克/像素双段撞色、其余平滑垂直渐变。</summary>
    public static Brush AccentGradient(Palette palette)
    {
        if (palette.UsesFlatSelectionAccent)
        {
            return Palette.Brush(palette.Accent);
        }
        if (palette.ThemeId == AppTheme.Blueprint)
        {
            return new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0),
                EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops =
                {
                    new GradientStop { Color = palette.Accent, Offset = 0 },
                    new GradientStop { Color = palette.Accent, Offset = 0.80 },
                    new GradientStop { Color = palette.AccentSecondary, Offset = 0.81 },
                    new GradientStop { Color = palette.AccentSecondary, Offset = 1 },
                },
            };
        }
        if (palette.ThemeId == AppTheme.Pixel)
        {
            return new LinearGradientBrush
            {
                StartPoint = new Windows.Foundation.Point(0.5, 0),
                EndPoint = new Windows.Foundation.Point(0.5, 1),
                GradientStops =
                {
                    new GradientStop { Color = palette.Accent, Offset = 0 },
                    new GradientStop { Color = palette.Accent, Offset = 0.58 },
                    new GradientStop { Color = palette.Warning, Offset = 0.59 },
                    new GradientStop { Color = palette.Warning, Offset = 1 },
                },
            };
        }
        return new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0.5, 0),
            EndPoint = new Windows.Foundation.Point(0.5, 1),
            GradientStops =
            {
                new GradientStop { Color = palette.Accent, Offset = 0 },
                new GradientStop { Color = palette.AccentSecondary, Offset = 1 },
            },
        };
    }

    /// <summary>胶囊操作按钮（对应 mac CapsuleActionButtonStyle）：用于多选操作条、表单确认等。</summary>
    public static Border ActionPillButton(
        Palette palette, string text, string? glyph, Action action,
        bool prominent = false, bool danger = false, bool enabled = true)
    {
        var fg = prominent ? palette.AccentForeground : danger ? palette.Danger : palette.TextPrimary;
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, VerticalAlignment = VerticalAlignment.Center };
        if (glyph is not null)
        {
            var icon = Glyph(glyph, 11, fg);
            icon.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(icon);
        }
        var label = Label(text, 12, fg, FontWeights.SemiBold);
        label.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(label);

        var button = new Border
        {
            Height = 28,
            Padding = new Thickness(11, 0, 11, 0),
            CornerRadius = new CornerRadius(palette.ControlCorner),
            BorderThickness = new Thickness(1),
            Opacity = enabled ? 1 : 0.42,
            IsHitTestVisible = enabled,
            Child = row,
        };
        void Paint(bool hover, bool pressed)
        {
            if (prominent)
            {
                button.Background = Palette.Brush(palette.Accent, pressed ? 0.80 : hover ? 0.92 : 1.0);
                button.BorderBrush = Palette.Brush(palette.Accent, 0.72);
            }
            else
            {
                button.Background = Palette.Brush(pressed ? palette.PressedFill : hover ? palette.BgHover : palette.BgHighlight);
                button.BorderBrush = Palette.Brush(hover ? Palette.Alpha(palette.Accent, 0.48) : palette.Border);
            }
        }
        Paint(false, false);
        if (enabled)
        {
            button.PointerEntered += (_, _) => Paint(true, false);
            button.PointerExited += (_, _) => Paint(false, false);
            button.PointerPressed += (_, _) => Paint(true, true);
            button.PointerReleased += (_, _) => Paint(true, false);
            button.Tapped += (_, e) =>
            {
                e.Handled = true;
                action();
            };
        }
        AutomationProperties.SetName(button, text);
        return button;
    }

    /// <summary>正在收集的收藏夹胶囊提示（对应 mac GroupCollectingChip）。</summary>
    public static Border GroupCollectingChip(ClipboardGroup group, Palette palette, Action onStop)
    {
        var tint = Palette.GroupColor(group.ColorIndex);
        var dot = new Ellipse { Width = 8, Height = 8, Fill = Palette.Brush(tint), VerticalAlignment = VerticalAlignment.Center };
        var text = Label(L($"正在收集：{group.Name}", $"Collecting: {group.Name}"), 11, palette.TextPrimary, FontWeights.SemiBold);
        text.MaxWidth = 140;
        text.VerticalAlignment = VerticalAlignment.Center;
        var stopIcon = Glyph(Icons.Stop, 10, palette.TextMuted);
        var stop = new Border
        {
            Width = 18,
            Height = 18,
            CornerRadius = new CornerRadius(Math.Min(9, palette.ControlCorner)),
            Background = Palette.Brush(Colors.Transparent),
            Child = stopIcon,
        };
        stop.PointerEntered += (_, _) => stopIcon.Foreground = Palette.Brush(palette.TextPrimary);
        stop.PointerExited += (_, _) => stopIcon.Foreground = Palette.Brush(palette.TextMuted);
        stop.Tapped += (_, e) =>
        {
            e.Handled = true;
            onStop();
        };
        ToolTipService.SetToolTip(stop, L("停止收集", "Stop Collecting"));

        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        content.Children.Add(dot);
        content.Children.Add(text);
        content.Children.Add(stop);
        return new Border
        {
            Height = 26,
            Padding = new Thickness(9, 0, 7, 0),
            CornerRadius = new CornerRadius(Math.Min(13, palette.PillCorner)),
            Background = Palette.Brush(tint, 0.16),
            BorderBrush = Palette.Brush(tint, 0.45),
            BorderThickness = new Thickness(1),
            Child = content,
        };
    }

    /// <summary>记录卡片顶部的收藏夹色带：属于几个收藏夹就分几段，最多 3 段，再多显示「+N」。</summary>
    public static Grid BuildGroupStripe(IReadOnlyList<int> colorIndexes, Palette palette)
    {
        var grid = new Grid { Height = 10, ColumnSpacing = 2, IsHitTestVisible = false };
        var shownCount = Math.Min(3, colorIndexes.Count);
        for (var i = 0; i < shownCount; i++)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var bar = new Border
            {
                Height = 3,
                VerticalAlignment = VerticalAlignment.Top,
                CornerRadius = new CornerRadius(1.5),
                Background = Palette.Brush(Palette.GroupColor(colorIndexes[i])),
            };
            Grid.SetColumn(bar, i);
            grid.Children.Add(bar);
        }
        if (colorIndexes.Count > shownCount)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var extra = Label($"+{colorIndexes.Count - shownCount}", 10, palette.TextMuted, FontWeights.Bold);
            extra.Margin = new Thickness(2, -3, 0, 0);
            Grid.SetColumn(extra, shownCount);
            grid.Children.Add(extra);
        }
        return grid;
    }

    /// <summary>托盘小卡片 / 列表行右侧的收藏夹彩色小圆点。</summary>
    public static StackPanel BuildFolderDots(IReadOnlyList<int> colorIndexes, Palette palette)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        var shownCount = Math.Min(3, colorIndexes.Count);
        for (var i = 0; i < shownCount; i++)
        {
            row.Children.Add(new Ellipse { Width = 6, Height = 6, Fill = Palette.Brush(Palette.GroupColor(colorIndexes[i])) });
        }
        if (colorIndexes.Count > shownCount)
        {
            row.Children.Add(Label($"+{colorIndexes.Count - shownCount}", 10, palette.TextMuted, FontWeights.SemiBold));
        }
        return row;
    }

    /// <summary>多选模式下卡片右上角的勾选圆圈。</summary>
    public static Border BuildMultiSelectBadge(bool isChecked, Palette palette) => new()
    {
        Width = 20,
        Height = 20,
        CornerRadius = new CornerRadius(Math.Min(10, palette.PillCorner)),
        Background = Palette.Brush(isChecked ? palette.Accent : palette.BgElevated, isChecked ? 1 : 0.9),
        BorderBrush = Palette.Brush(isChecked ? palette.Accent : palette.Border),
        BorderThickness = new Thickness(1.5),
        IsHitTestVisible = false,
        Child = isChecked ? Glyph(Icons.Check, 10, palette.AccentForeground) : null,
    };

    /// <summary>生成安全的本地文件 URI，避免路径中的 #、% 等字符被解析成片段或转义。</summary>
    public static Uri FileUri(string path) =>
        new UriBuilder { Scheme = Uri.UriSchemeFile, Host = "", Path = System.IO.Path.GetFullPath(path) }.Uri;

    /// <summary>「收藏到」菜单项列表：最近 5 个收藏夹（已在其中的打勾，再点移出）、更多收藏夹、新建收藏夹。</summary>
    public static List<MenuFlyoutItemBase> BuildAddToFolderItems(
        IReadOnlyList<ClipboardGroupSummary> groups,
        IReadOnlyDictionary<Guid, List<Guid>> membership,
        IReadOnlyList<Guid> recordIds,
        Action<Guid, bool> setMembership,
        Action onNewFolder)
    {
        var items = new List<MenuFlyoutItemBase>();
        var (recent, others) = FavoriteFolderPresentation.SplitMenuGroups(groups);

        bool ContainsAll(Guid groupId) =>
            recordIds.Count > 0 && recordIds.All(id => membership.TryGetValue(id, out var list) && list.Contains(groupId));

        ToggleMenuFlyoutItem GroupToggle(ClipboardGroup group)
        {
            var isMember = ContainsAll(group.Id);
            var item = new ToggleMenuFlyoutItem { Text = group.Name, IsChecked = isMember };
            item.Click += (_, _) => setMembership(group.Id, !isMember);
            return item;
        }

        foreach (var group in recent) items.Add(GroupToggle(group));
        if (others.Count > 0)
        {
            var more = new MenuFlyoutSubItem { Text = L("更多收藏夹", "More Folders") };
            foreach (var group in others) more.Items.Add(GroupToggle(group));
            items.Add(more);
        }
        if (items.Count > 0) items.Add(new MenuFlyoutSeparator());
        var create = new MenuFlyoutItem { Text = L("新建收藏夹…", "New Folder…"), Icon = new FontIcon { Glyph = Icons.FolderAdd } };
        create.Click += (_, _) => onNewFolder();
        items.Add(create);
        return items;
    }

    /// <summary>「收藏到」子菜单：最近 5 个收藏夹（已在其中的打勾，再点移出）、更多收藏夹、新建收藏夹。</summary>
    public static MenuFlyoutSubItem BuildAddToFolderSubMenu(
        IReadOnlyList<ClipboardGroupSummary> groups,
        IReadOnlyDictionary<Guid, List<Guid>> membership,
        IReadOnlyList<Guid> recordIds,
        Action<Guid, bool> setMembership,
        Action onNewFolder)
    {
        var sub = new MenuFlyoutSubItem { Text = L("收藏到", "Add to Folder"), Icon = new FontIcon { Glyph = Icons.Folder } };
        foreach (var item in BuildAddToFolderItems(groups, membership, recordIds, setMembership, onNewFolder))
        {
            sub.Items.Add(item);
        }
        return sub;
    }

    /// <summary>收藏夹卡片的右键菜单项，历史面板与托盘小面板共用。</summary>
    public static List<MenuFlyoutItemBase> BuildFolderContextMenuItems(
        ClipboardGroup group, bool isCollecting, Palette palette,
        Action onOpen, Action onEdit, Action onToggleCollecting, Action onDelete)
    {
        MenuFlyoutItem Item(string text, string glyph, Action action)
        {
            var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph } };
            item.Click += (_, _) => action();
            return item;
        }
        var delete = Item(L("删除收藏夹", "Delete Folder"), Icons.Delete, onDelete);
        delete.Foreground = Palette.Brush(palette.Danger);
        return
        [
            Item(L("打开", "Open"), Icons.Grid, onOpen),
            Item(L("重命名和颜色…", "Rename & Color…"), Icons.Edit, onEdit),
            Item(isCollecting ? L("停止收集", "Stop Collecting") : L("开始收集", "Start Collecting"), isCollecting ? Icons.Stop : Icons.Download, onToggleCollecting),
            new MenuFlyoutSeparator(),
            delete,
        ];
    }

    private static class Colors
    {
        public static readonly Color Transparent = Color.FromArgb(0, 0, 0, 0);
    }
}
