using Microsoft.UI.Xaml;
using WinRT;

namespace PastePlus.App.Views;

/// <summary>WinUI 内置资源的取用方式。</summary>
internal static class WindowChrome
{
    /// <summary>
    /// 取 WinUI 内置样式（如 CaptionTextBlockStyle）。这些对象由 XAML 在原生层创建，Native AOT 下
    /// 投影出来的只是通用的 DependencyObject，直接强转 (Style) 会抛 InvalidCastException，要用 As 按接口转换。
    /// </summary>
    public static Style Style(string key) => Application.Current.Resources[key].As<Style>();
}
