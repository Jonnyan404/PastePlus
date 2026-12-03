using Microsoft.UI;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using PastePlus.Native.Windowing;

namespace PastePlus.App.Views;

/// <summary>
/// 完全透明的窗口背景：晾衣架面板里卡片直接悬在桌面上。
/// WinUI 3 没有现成的透明背景，这里给窗口一块透明的系统合成画刷，再让 DWM 按逐像素 alpha 合成窗口。
/// </summary>
internal sealed partial class TransparentBackdrop : SystemBackdrop
{
    private Windows.UI.Composition.Compositor? _compositor;

    protected override void OnTargetConnected(ICompositionSupportsSystemBackdrop connectedTarget, XamlRoot xamlRoot)
    {
        base.OnTargetConnected(connectedTarget, xamlRoot);
        TransparentWindow.EnsureSystemDispatcherQueue();
        _compositor ??= new Windows.UI.Composition.Compositor();
        connectedTarget.SystemBackdrop = _compositor.CreateColorBrush(Windows.UI.Color.FromArgb(0, 0, 0, 0));
        TransparentWindow.EnablePerPixelAlpha(Win32Interop.GetWindowFromWindowId(xamlRoot.ContentIslandEnvironment.AppWindowId));
    }

    protected override void OnTargetDisconnected(ICompositionSupportsSystemBackdrop disconnectedTarget)
    {
        base.OnTargetDisconnected(disconnectedTarget);
        disconnectedTarget.SystemBackdrop = null;
        _compositor?.Dispose();
        _compositor = null;
    }

    protected override void OnDefaultSystemBackdropConfigurationChanged(
        ICompositionSupportsSystemBackdrop target,
        XamlRoot xamlRoot)
    {
        // 透明背景始终使用 0 alpha 画刷，不依赖系统主题配置；
        // 不调用基类实现，避免晾衣架等浮动窗口在切换主题（RequestedTheme 变化）时触发 E_INVALIDARG (target) 崩溃。
    }
}
