using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Settings;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 右上角删除按钮（mac 0.18.12）：默认删除当前筛选下的全部记录，可勾选删除全部历史、同时删除收藏。
/// 确认框放在面板里，打开期间按键先交给它处理。
/// </summary>
public sealed partial class HistoryWindow
{
    private DeleteConfirmationView? _deleteDialog;

    private void ShowDeleteConfirmation()
    {
        if (_deleteDialog is not null || !_selectedTab.ShowsHistoryRecords()) return;
        var state = new HistoryDeleteConfirmation(_selectedTab.QueryFilter(), favorites: _selectedTab == HistoryTab.Favorites, _selectedTab.Title());
        _deleteDialog = new DeleteConfirmationView(_palette, state, _history.CountRecords, DeleteConfirmed, () => CloseDeleteConfirmation(), withScrim: !_clothesline);
        var element = _deleteDialog.Element;
        if (_clothesline)
        {
            // 晾衣架背景透明：确认框悬浮在工具条位置，只有它自己接收鼠标。
            ExpandToolbar();
            element.VerticalAlignment = VerticalAlignment.Top;
            element.Margin = new Thickness(0, 6, 0, 0);
            element.SizeChanged += (_, _) => UpdateHitRegion();
        }
        else Grid.SetRowSpan(element, 3);
        _root.Children.Add(element);
        UpdateHitRegion();
    }

    private void CloseDeleteConfirmation(bool refocus = true)
    {
        if (_deleteDialog is null) return;
        _root.Children.Remove(_deleteDialog.Element);
        _deleteDialog = null;
        UpdateHitRegion();
        ScheduleToolbarCollapse();
        if (refocus && AppWindow.IsVisible) FocusInput();
    }

    private async void DeleteConfirmed(HistoryDeletion deletion)
    {
        CloseDeleteConfirmation();
        try
        {
            var removed = await Task.Run(() => _history.DeleteRecords(deletion));
            if (_destroying) return;
            ShowBanner(removed > 0
                ? L($"已删除 {removed} 条记录", removed == 1 ? "Deleted 1 item" : $"Deleted {removed} items")
                : L("没有可删除的记录", "No items to delete"), Icons.Delete, _palette.Danger);
        }
        catch (Exception error)
        {
            Log.Error("批量删除历史失败", error);
            if (!_destroying) ShowBanner(L("删除失败，请检查磁盘空间和文件权限。", "Delete failed. Check disk space and permissions."), Icons.Warning, _palette.Danger);
        }
    }
}
