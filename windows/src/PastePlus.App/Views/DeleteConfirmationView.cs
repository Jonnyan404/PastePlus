using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using Windows.System;
using Windows.UI;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 面板内的删除二次确认框（mac 版 HistoryDeleteConfirmationDialog），卡片栏、晾衣架和托盘窗口共用。
/// 排版沿用系统提醒框：左侧图标，标题、条数和勾选项共用一条文字列；
/// 分隔线下左侧是键盘提示，右侧是等宽的取消与删除按钮。焦点默认在取消。
/// </summary>
internal sealed class DeleteConfirmationView
{
    private const double CardWidth = 292;
    private const double IconSize = 30;
    private const double ButtonWidth = 64;

    private readonly Palette _palette;
    private readonly HistoryDeleteConfirmation _state;
    private readonly Func<HistoryDeletion, int> _count;
    private readonly Action<HistoryDeletion> _confirm;
    private readonly Action _cancel;
    private readonly TextBlock _title;
    private readonly TextBlock _detail;
    private readonly Button _cancelButton;
    private readonly Button _deleteButton;
    private bool _countFailed;

    /// <param name="withScrim">卡片栏和托盘用半透明遮罩挡住下层；晾衣架背景透明，只显示确认框本身。</param>
    public DeleteConfirmationView(
        Palette palette, HistoryDeleteConfirmation state, Func<HistoryDeletion, int> count,
        Action<HistoryDeletion> confirm, Action cancel, bool withScrim)
    {
        _palette = palette;
        _state = state;
        _count = count;
        _confirm = confirm;
        _cancel = cancel;

        _title = Label("", 13, palette.TextPrimary, FontWeights.SemiBold);
        _detail = Label("", 11, palette.TextSecondary);
        _detail.TextWrapping = TextWrapping.Wrap;
        _detail.MaxLines = 2;
        _detail.Margin = new Thickness(0, 3, 0, 0);

        var text = new StackPanel();
        text.Children.Add(_title);
        text.Children.Add(_detail);
        var options = new StackPanel { Spacing = 2, Margin = new Thickness(0, 10, 0, 0) };
        if (state.ShowsDeleteAllOption)
            options.Children.Add(Option(L("删除全部历史记录", "Delete all history"), value => _state.SetDeleteAll(value)));
        if (!state.IncludeFavoritesLocked)
            options.Children.Add(Option(L("同时删除收藏和收藏夹", "Also delete starred items and folders"), value => _state.SetIncludeFavorites(value)));
        if (options.Children.Count > 0) text.Children.Add(options);

        var icon = new Border
        {
            Width = IconSize,
            Height = IconSize,
            CornerRadius = new CornerRadius(IconSize / 2),
            Background = Palette.Brush(palette.Danger, 0.14),
            VerticalAlignment = VerticalAlignment.Top,
            Child = Glyph(Icons.Delete, 13, palette.Danger),
        };
        var top = new Grid { ColumnSpacing = 12, Padding = new Thickness(16, 16, 16, 14) };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(IconSize) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        Grid.SetColumn(text, 1);
        top.Children.Add(icon);
        top.Children.Add(text);

        _cancelButton = ChoiceButton(L("取消", "Cancel"), destructive: false);
        _deleteButton = ChoiceButton(L("删除", "Delete"), destructive: true);
        _cancelButton.Click += (_, _) => _cancel();
        _deleteButton.Click += (_, _) => Confirm();
        _cancelButton.GotFocus += (_, _) => _state.MoveFocus(toConfirm: false);
        _deleteButton.GotFocus += (_, _) => _state.MoveFocus(toConfirm: true);

        var hint = Label(L("← → 切换　Enter 执行", "← → Switch   Enter Confirm"), 10, palette.TextDim);
        hint.VerticalAlignment = VerticalAlignment.Center;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        buttons.Children.Add(_cancelButton);
        buttons.Children.Add(_deleteButton);
        var footer = new Grid { Padding = new Thickness(16, 10, 16, 10) };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(buttons, 1);
        footer.Children.Add(hint);
        footer.Children.Add(buttons);

        var layout = new StackPanel();
        layout.Children.Add(top);
        layout.Children.Add(new Border { Height = 1, Background = Palette.Brush(palette.Border) });
        layout.Children.Add(footer);

        Card = new Border
        {
            Width = CardWidth,
            CornerRadius = new CornerRadius(palette.CardCorner),
            Background = Palette.Brush(palette.BgElevated),
            BorderBrush = Palette.Brush(palette.Border),
            BorderThickness = new Thickness(1),
            Child = layout,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(Card, L("删除确认", "Confirm Delete"));
        // 浮层阴影（DESIGN 第 2 节）：底板放在卡片下面，与卡片同尺寸。
        // 晾衣架（不带遮罩、在透明分层窗口里）不加阴影：那里的合成阴影会画成一块深色矩形。
        var host = new Grid
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        if (withScrim)
        {
            var shadowHost = new Border();
            Palette.ApplyShadow(new RoundedShadow(shadowHost, (float)palette.CardCorner), palette, palette.BgElevated, radius: 12, opacity: palette.ElevatedShadowOpacity, offsetY: 4);
            host.Children.Add(shadowHost);
        }
        host.Children.Add(Card);

        if (withScrim)
        {
            var scrim = new Grid { Background = Palette.Brush(Color.FromArgb(71, 0, 0, 0)) };
            // 遮罩吞掉点击，不让下层卡片被选中；点遮罩不关闭，避免误触。
            scrim.Tapped += (_, e) => e.Handled = true;
            scrim.Children.Add(host);
            Element = scrim;
        }
        else Element = host;

        Element.Loaded += (_, _) => _cancelButton.Focus(FocusState.Keyboard);
        Render();
        RefreshCount();
    }

    /// <summary>放进窗口的元素：带遮罩时是整层遮罩，否则就是确认框本身。</summary>
    public FrameworkElement Element { get; }

    /// <summary>确认框本身，晾衣架用它登记鼠标命中区域。</summary>
    public Border Card { get; }

    /// <summary>
    /// 确认框打开期间由窗口先调用：左右键或 Tab 切换按钮，Enter 执行焦点按钮，Esc 取消。
    /// 返回 false 的按键交给当前焦点控件（例如空格切换勾选框），不再触发面板自己的快捷键。
    /// </summary>
    public bool HandleKey(VirtualKey key)
    {
        switch (key)
        {
            case VirtualKey.Left:
                _state.MoveFocus(toConfirm: false);
                break;
            case VirtualKey.Right:
                _state.MoveFocus(toConfirm: true);
                break;
            case VirtualKey.Tab:
                _state.ToggleFocus();
                break;
            case VirtualKey.Escape:
                _cancel();
                return true;
            case VirtualKey.Enter:
                if (_state.FocusedChoice == HistoryDeleteConfirmation.Choice.Confirm) Confirm();
                else _cancel();
                return true;
            default:
                return false;
        }
        FocusChoice();
        return true;
    }

    private void Confirm()
    {
        if (_state.CanConfirm) _confirm(_state.Deletion);
    }

    private void FocusChoice()
    {
        var target = _state.FocusedChoice == HistoryDeleteConfirmation.Choice.Confirm ? _deleteButton : _cancelButton;
        target.Focus(FocusState.Keyboard);
    }

    private CheckBox Option(string title, Action<bool> apply)
    {
        var box = new CheckBox
        {
            Content = title,
            FontSize = 12,
            MinHeight = 28,
            Padding = new Thickness(6, 0, 0, 0),
            Foreground = Palette.Brush(_palette.TextPrimary),
            IsChecked = false,
        };
        box.Click += (_, _) =>
        {
            apply(box.IsChecked == true);
            Render();
            RefreshCount();
        };
        return box;
    }

    private Button ChoiceButton(string title, bool destructive)
    {
        var background = destructive ? _palette.Danger : _palette.BgHighlight;
        var foreground = destructive ? Colors.White : _palette.TextPrimary;
        var button = new Button
        {
            Content = SingleLineContent(title),
            Width = ButtonWidth,
            Height = 30,
            Padding = new Thickness(0),
            FontSize = 12,
            FontWeight = FontWeights.SemiBold,
            CornerRadius = new CornerRadius(_palette.ControlCorner),
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Center,
            FocusVisualPrimaryBrush = Palette.Brush(_palette.Accent),
            FocusVisualPrimaryThickness = new Thickness(2),
        };
        // 轻量样式：按状态覆盖 Button 模板里的画刷，悬停和按下只改变明暗。
        foreach (var (state, opacity) in new[] { ("", 1.0), ("PointerOver", 0.88), ("Pressed", 0.76), ("Disabled", 0.4) })
        {
            button.Resources["ButtonBackground" + state] = Palette.Brush(background, opacity);
            button.Resources["ButtonForeground" + state] = Palette.Brush(foreground, state == "Disabled" ? 0.6 : 1);
            button.Resources["ButtonBorderBrush" + state] = Palette.Brush(destructive ? background : _palette.Border, opacity);
        }
        return button;
    }

    private void Render()
    {
        _title.Text = _state.Title;
        _detail.Text = _countFailed && _state.MatchingCount is null ? L("删除后无法恢复。", "Deleted items cannot be recovered.") : _state.Detail;
        _deleteButton.IsEnabled = _state.CanConfirm;
        if (!_state.CanConfirm && _deleteButton.FocusState != FocusState.Unfocused) _cancelButton.Focus(FocusState.Keyboard);
    }

    /// <summary>每次范围变化都在后台重新统计；结果回来时范围已经又变了就丢弃。</summary>
    private async void RefreshCount()
    {
        var deletion = _state.Deletion;
        try
        {
            try
            {
                var count = await Task.Run(() => _count(deletion));
                if (_state.Deletion != deletion) return;
                _countFailed = false;
                _state.SetMatchingCount(count, deletion);
            }
            catch (Exception error)
            {
                Log.Error("统计待删除记录失败", error);
                _countFailed = true;
            }
            Render();
        }
        catch (Exception error)
        {
            Log.Error("刷新删除确认界面失败", error);
        }
    }
}
