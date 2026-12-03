using PastePlus.Core.Models;

namespace PastePlus.Core.Presentation;

/// <summary>托盘的历史标签与待办、二维码入口。</summary>
public enum TrayTab { Favorites, Text, Images, Todos, QrCodes }

public static class TrayTabs
{
    public static string Title(this TrayTab tab) => tab switch
    {
        TrayTab.Favorites => L("收藏", "Starred"),
        TrayTab.Images => L("图片", "Images"),
        TrayTab.Todos => L("待办", "Todos"),
        TrayTab.QrCodes => L("二维码", "QR"),
        _ => L("文本", "Text"),
    };

    /// <summary>每次从完整历史读取当前标签，不依赖历史面板的筛选。</summary>
    public static HistoryQuery Query(this TrayTab tab) => new(
        Filter: tab switch { TrayTab.Text => HistoryFilter.TextAndLink, TrayTab.Images => HistoryFilter.Image, _ => HistoryFilter.All },
        FavoritesOnly: tab == TrayTab.Favorites, Limit: tab == TrayTab.Images ? 30 : 40);
}
