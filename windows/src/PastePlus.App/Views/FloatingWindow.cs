using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using PastePlus.Native.Windowing;

namespace PastePlus.App.Views;

/// <summary>
/// 透明背景的浮动窗口（晾衣架、录屏 / 长截图浮条、倒计时、拼接预览）。
/// 做法：第一次显示前加 WS_EX_LAYERED（不设置分层属性）、透明 SystemBackdrop、把标题栏并进内容并收起。
/// 只用 DWM blur-behind 的旧做法在部分机器上底色是不透明的白 / 黑（用户 0.9.3 反馈，CI 的 Windows Server 上复现）。
/// WinUI 还会在客户区外留一圈细框（WS_DLGFRAME，改样式会被它改回去），显示后用窗口区域把它裁掉。
/// </summary>
internal static class FloatingWindow
{
    /// <summary>在构造函数里、窗口第一次显示前调用。</summary>
    public static void Prepare(Window window)
    {
        TransparentWindow.MakeLayered(Win32Interop.GetWindowFromWindowId(window.AppWindow.Id));
        window.ExtendsContentIntoTitleBar = true;
        window.AppWindow.TitleBar.PreferredHeightOption = TitleBarHeightOption.Collapsed;
        window.SystemBackdrop = new TransparentBackdrop();
    }

    /// <summary>显示或改变大小之后调用：只保留客户区，裁掉外面那圈细框。</summary>
    public static void ClipToClient(Window window)
    {
        var hwnd = Win32Interop.GetWindowFromWindowId(window.AppWindow.Id);
        TransparentWindow.SetHitRegion(hwnd, [WindowHelper.ClientRectInWindow(hwnd)]);
    }
}
