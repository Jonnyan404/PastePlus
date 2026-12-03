using PastePlus.Core.Diagnostics;
using PastePlus.Core.Records;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

public sealed partial class HistoryWindow
{
    private void PinSelected()
    {
        if (Selected is { } record) PinRequested?.Invoke(this, record);
    }

    private async Task ToggleSelectedFavoriteAsync()
    {
        if (Selected is not { } record) return;
        try
        {
            await Task.Run(() => _history.ToggleFavorite(record));
            if (_destroying) return;
            ShowBanner(record.IsFavorite ? L("已取消收藏", "Removed star") : L("已收藏", "Starred"), Icons.Favorite, _palette.Warning);
        }
        catch (Exception error)
        {
            Log.Error("修改收藏失败", error);
            if (!_destroying) ShowBanner(L("无法修改收藏，请检查磁盘空间和文件权限。", "Could not update star. Check disk space and permissions."), Icons.Warning, _palette.Danger);
        }
    }

    private async Task DownloadSelectedAsync()
    {
        if (Selected is not { } record) return;
        try
        {
            var downloads = Windows.Storage.UserDataPaths.GetDefault().Downloads;
            await Task.Run(() => ClipboardRecordExport.Save(record, _history.ImageFilePath(record), downloads));
            if (_destroying) return;
            ShowBanner(L("已保存到下载文件夹", "Saved to Downloads"), Icons.Download, _palette.Success);
        }
        catch (Exception error)
        {
            Log.Error("下载记录失败", error);
            if (!_destroying) ShowBanner(L("无法保存记录，请检查文件和下载目录。", "Could not save item. Check the file and Downloads folder."), Icons.Warning, _palette.Danger);
        }
    }
}
