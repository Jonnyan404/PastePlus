using Microsoft.UI.Xaml;
using Windows.Foundation;

namespace PastePlus.App.Views;

internal static class WindowEvents
{
    /// <summary>窗口关闭时执行一次 <paramref name="action"/>；执行前先退订。</summary>
    /// <remarks>
    /// Window 不像 XAML 元素那样参与引用跟踪：原生窗口握着 Closed 回调，回调多半又引用着窗口自己，
    /// 这个环垃圾回收认不出来，关掉的窗口连同里面的东西一直留在内存里（CI 上钉图、录屏浮条、拼图、待办关掉后都还在）。
    /// 回调触发时先退订，原生窗口就放开了它，环随之断开。临时窗口的 Closed 一律用它订阅。
    /// </remarks>
    public static void WhenClosed(this Window window, Action action)
    {
        TypedEventHandler<object, WindowEventArgs>? handler = null;
        handler = (sender, _) =>
        {
            ((Window)sender).Closed -= handler;
            action();
        };
        window.Closed += handler;
    }
}
