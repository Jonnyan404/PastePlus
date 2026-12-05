using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using PastePlus.Core.Diagnostics;
using PastePlus.Native.Windowing;
using WinRT;

namespace PastePlus.App.Views;

/// <summary>WinUI 内置资源与通用窗口外观辅助。</summary>
internal static class WindowChrome
{
    private const int ENotImpl = unchecked((int)0x80004001);
    private static volatile bool _switcherApiUnsupported;

    /// <summary>
    /// 取 WinUI 内置样式（如 CaptionTextBlockStyle）。这些对象由 XAML 在原生层创建，Native AOT 下
    /// 投影出来的只是通用的 DependencyObject，直接强转 (Style) 会抛 InvalidCastException，要用 As 按接口转换。
    /// </summary>
    public static Style Style(string key) => Application.Current.Resources[key].As<Style>();

    /// <summary>
    /// 隐藏窗口的任务栏图标与 Alt+Tab 入口。
    /// 优先调用 AppWindow.IsShownInSwitchers；在 Windows 11 23H2（22631）等返回 E_NOTIMPL 的系统上
    /// 捕获异常并降级为 Win32 WS_EX_TOOLWINDOW（同时移除 WS_EX_APPWINDOW），避免启动或弹窗崩溃。
    /// </summary>
    public static void HideFromSwitchers(Window window)
    {
        var appWindow = window.AppWindow;
        if (!_switcherApiUnsupported)
        {
            try
            {
                appWindow.IsShownInSwitchers = false;
                return;
            }
            catch (Exception error) when (error is NotImplementedException or PlatformNotSupportedException
                || (error is COMException com && com.HResult == ENotImpl))
            {
                _switcherApiUnsupported = true;
                Log.Warn($"AppWindow.IsShownInSwitchers 不受当前系统支持（{error.GetType().Name}: {error.Message.ReplaceLineEndings(" ").Trim()}），降级为 Win32 WS_EX_TOOLWINDOW");
            }
            catch (Exception error)
            {
                Log.Warn($"设置 AppWindow.IsShownInSwitchers 失败（{error.GetType().Name}: {error.Message.ReplaceLineEndings(" ").Trim()}），降级为 Win32 WS_EX_TOOLWINDOW");
            }
        }

        WindowHelper.HideFromSwitchers(Win32Interop.GetWindowFromWindowId(appWindow.Id));
    }
}
