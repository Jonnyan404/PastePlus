using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Dwm;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Windowing;

/// <summary>
/// 透明窗口（晾衣架面板）需要的系统能力：逐像素透明的窗口背景，以及只让有内容的区域接收鼠标。
/// </summary>
public static unsafe partial class TransparentWindow
{
    /// <summary>
    /// 让窗口支持逐像素透明：对一块屏幕外的空区域开启 blur-behind，DWM 就会按内容的 alpha 合成窗口，
    /// 而不是把透明部分画成黑色。配合透明的 SystemBackdrop 使用。
    /// </summary>
    public static void EnablePerPixelAlpha(nint window)
    {
        var region = PInvoke.CreateRectRgn(-2, -2, -1, -1);
        if (!region.IsNull)
        {
            try
            {
                var blur = new DWM_BLURBEHIND
                {
                    dwFlags = PInvoke.DWM_BB_ENABLE | PInvoke.DWM_BB_BLURREGION,
                    fEnable = true,
                    hRgnBlur = region,
                };
                PInvoke.DwmEnableBlurBehindWindow((HWND)(void*)window, in blur);
            }
            finally
            {
                PInvoke.DeleteObject(region);
            }
        }
        var corner = (int)DWM_WINDOW_CORNER_PREFERENCE.DWMWCP_DONOTROUND;
        PInvoke.DwmSetWindowAttribute((HWND)(void*)window, DWMWINDOWATTRIBUTE.DWMWA_WINDOW_CORNER_PREFERENCE, &corner, sizeof(int));

        PastePlus.Core.Diagnostics.Log.Info($"晾衣架透明窗口：{WindowHelper.DescribeStyle(window)}");
    }

    private const string PersistentLayeredProp = "PastePlus.PersistentLayered";

    /// <summary>
    /// 加上 WS_EX_LAYERED 但不调用 SetLayeredWindowAttributes：DWM 不再给窗口准备不透明的重定向位图，
    /// WinUI 合成出的透明像素直接透出桌面。调用 SetLayeredWindowAttributes 反而会退回不透明位图（底色变白）。
    /// 必须在窗口第一次显示前调用。
    /// </summary>
    public static void MakeLayered(nint window)
    {
        var hwnd = (HWND)(void*)window;
        var style = (WINDOW_EX_STYLE)(uint)PInvoke.GetWindowLongPtr(hwnd, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE);
        PInvoke.SetWindowLongPtr(hwnd, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE, (nint)(uint)(style | WINDOW_EX_STYLE.WS_EX_LAYERED));
        fixed (char* prop = PersistentLayeredProp)
            PInvoke.SetProp(hwnd, prop, new HANDLE((void*)1));
    }



    /// <summary>
    /// 只有这些矩形（窗口坐标，物理像素）接收鼠标，之外的点击直接落到下层窗口，跨进程也有效。
    /// 窗口区域同时会裁掉区域外的绘制，所以矩形要覆盖所有可见内容。传入空集合时恢复整个窗口。
    /// </summary>
    public static void SetHitRegion(nint window, IReadOnlyList<(int X, int Y, int Width, int Height)> rects)
    {
        var hwnd = (HWND)(void*)window;
        if (rects.Count == 0)
        {
            PInvoke.SetWindowRgn(hwnd, HRGN.Null, true);
            return;
        }
        var combined = PInvoke.CreateRectRgn(0, 0, 0, 0);
        if (combined.IsNull) return;
        foreach (var (x, y, width, height) in rects)
        {
            var part = PInvoke.CreateRectRgn(x, y, x + width, y + height);
            if (part.IsNull) continue;
            PInvoke.CombineRgn(combined, combined, part, RGN_COMBINE_MODE.RGN_OR);
            PInvoke.DeleteObject(part);
        }
        // 设置成功后区域归系统所有，不能再删除；失败时才需要自己释放。
        if (PInvoke.SetWindowRgn(hwnd, combined, true) == 0) PInvoke.DeleteObject(combined);
    }

    /// <summary>
    /// 让整个窗口暂时不接收鼠标（拖拽卡片时用）：鼠标和拖放都会落到下层窗口，否则落点在面板范围内时
    /// 下层应用收不到 drop。非持久分层窗口可通过 <paramref name="alpha"/> 同步调整整体不透明度。
    /// </summary>
    public static void SetMouseTransparent(nint window, bool transparent, byte alpha = 255)
    {
        if (window == 0) return;
        var hwnd = (HWND)(void*)window;
        var style = (WINDOW_EX_STYLE)(uint)PInvoke.GetWindowLongPtr(hwnd, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE);
        // 本来就是分层窗口（晾衣架）时只切换 WS_EX_TRANSPARENT，不能动分层属性，否则透明背景会变成不透明。
        bool persistent;
        fixed (char* prop = PersistentLayeredProp)
            persistent = !PInvoke.GetProp(hwnd, prop).IsNull;
        var flags = persistent ? WINDOW_EX_STYLE.WS_EX_TRANSPARENT : WINDOW_EX_STYLE.WS_EX_LAYERED | WINDOW_EX_STYLE.WS_EX_TRANSPARENT;
        var next = transparent ? style | flags : style & ~flags;
        if (next != style)
        {
            PInvoke.SetWindowLongPtr(hwnd, WINDOW_LONG_PTR_INDEX.GWL_EXSTYLE, (nint)(uint)next);
        }
        if (transparent && !persistent)
        {
            PInvoke.SetLayeredWindowAttributes(hwnd, default, alpha, LAYERED_WINDOW_ATTRIBUTES_FLAGS.LWA_ALPHA);
        }
    }

    /// <summary>屏幕坐标处的顶层窗口（物理像素），没有时返回 0。</summary>
    public static nint TopLevelWindowAt(int x, int y)
    {
        var window = PInvoke.WindowFromPoint(new System.Drawing.Point(x, y));
        if (window.IsNull) return 0;
        var root = PInvoke.GetAncestor(window, GET_ANCESTOR_FLAGS.GA_ROOT);
        return (nint)(root.IsNull ? window : root).Value;
    }

    /// <summary>
    /// 创建系统合成器（Windows.UI.Composition）前，当前线程需要一个 Windows.System 的 DispatcherQueue。
    /// WinUI 3 的界面线程只有 Microsoft.UI 的那一个，所以这里补建一个，并一直保留。
    /// </summary>
    public static void EnsureSystemDispatcherQueue()
    {
        if (Windows.System.DispatcherQueue.GetForCurrentThread() is not null || _systemQueueController != 0) return;
        var options = new DispatcherQueueOptions
        {
            Size = sizeof(DispatcherQueueOptions),
            ThreadType = 2, // DQTYPE_THREAD_CURRENT
            ApartmentType = 2, // DQTAT_COM_STA
        };
        Marshal.ThrowExceptionForHR(CreateDispatcherQueueController(options, out _systemQueueController));
    }

    private static nint _systemQueueController;

    [StructLayout(LayoutKind.Sequential)]
    private struct DispatcherQueueOptions
    {
        public int Size;
        public int ThreadType;
        public int ApartmentType;
    }

    [LibraryImport("CoreMessaging.dll")]
    private static partial int CreateDispatcherQueueController(DispatcherQueueOptions options, out nint controller);
}
