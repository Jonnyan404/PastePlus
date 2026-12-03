using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Windowing;

/// <summary>
/// 录屏时框住录制区域的强调色细框（mac RecordRegionFrameView）：画在选区外侧，不会被录进去；
/// 鼠标点击直接穿透，不抢焦点，也不出现在任务栏。用一个纯色窗口加环形窗口区域实现，不需要透明合成。
/// </summary>
public sealed unsafe partial class RegionFrame : IDisposable
{
    private const string ClassName = "PastePlus.RegionFrame";
    private static readonly Lock ClassGate = new();
    private static readonly ConcurrentDictionary<nint, uint> WindowColors = [];
    private static bool _classRegistered;
    private HWND _hwnd;

    /// <param name="x">录制区域（屏幕物理像素）。</param>
    /// <param name="rgb">0xRRGGBB。</param>
    /// <param name="scale">所在屏幕的缩放比例，框的粗细和外扩按它换算。</param>
    public RegionFrame(int x, int y, int width, int height, uint rgb, double scale)
    {
        var instance = (HINSTANCE)(void*)PInvoke.GetModuleHandle(default(PCWSTR));
        RegisterClassOnce(instance);
        // mac：框比选区外扩 3pt，线宽 2.5pt，画在外扩后的边界内侧。
        var outset = (int)Math.Round(3 * scale);
        var thickness = Math.Max(2, (int)Math.Round(2.5 * scale));
        var left = x - outset;
        var top = y - outset;
        var outerWidth = width + 2 * outset;
        var outerHeight = height + 2 * outset;
        fixed (char* name = ClassName)
        {
            _hwnd = PInvoke.CreateWindowEx(
                WINDOW_EX_STYLE.WS_EX_TOOLWINDOW | WINDOW_EX_STYLE.WS_EX_TOPMOST | WINDOW_EX_STYLE.WS_EX_LAYERED | WINDOW_EX_STYLE.WS_EX_TRANSPARENT | WINDOW_EX_STYLE.WS_EX_NOACTIVATE,
                name, name, WINDOW_STYLE.WS_POPUP, left, top, outerWidth, outerHeight, HWND.Null, HMENU.Null, instance, null);
        }
        if (_hwnd.IsNull) throw new InvalidOperationException($"创建录屏边框失败：{Marshal.GetLastPInvokeError()}");
        // GDI 颜色是 0x00BBGGRR。
        WindowColors[(nint)_hwnd.Value] = ((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF);
        PInvoke.SetLayeredWindowAttributes(_hwnd, default, 255, LAYERED_WINDOW_ATTRIBUTES_FLAGS.LWA_ALPHA);
        var outer = PInvoke.CreateRectRgn(0, 0, outerWidth, outerHeight);
        var inner = PInvoke.CreateRectRgn(thickness, thickness, outerWidth - thickness, outerHeight - thickness);
        if (!outer.IsNull && !inner.IsNull)
        {
            PInvoke.CombineRgn(outer, outer, inner, RGN_COMBINE_MODE.RGN_DIFF);
            PInvoke.DeleteObject(inner);
            if (PInvoke.SetWindowRgn(_hwnd, outer, true) == 0) PInvoke.DeleteObject(outer);
        }
        else
        {
            if (!outer.IsNull) PInvoke.DeleteObject(outer);
            if (!inner.IsNull) PInvoke.DeleteObject(inner);
        }
        CaptureExclusion.Exclude((nint)_hwnd.Value);
        ShowWindow((nint)_hwnd.Value, 4); // SW_SHOWNOACTIVATE
    }

    private static void RegisterClassOnce(HINSTANCE instance)
    {
        lock (ClassGate)
        {
            if (_classRegistered) return;
            fixed (char* name = ClassName)
            {
                var windowClass = new WNDCLASSEXW
                {
                    cbSize = (uint)sizeof(WNDCLASSEXW),
                    lpfnWndProc = &WindowProc,
                    hInstance = instance,
                    lpszClassName = name,
                };
                if (PInvoke.RegisterClassEx(in windowClass) == 0)
                    throw new InvalidOperationException($"注册录屏边框窗口类失败：{Marshal.GetLastPInvokeError()}");
            }
            _classRegistered = true;
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static LRESULT WindowProc(HWND hwnd, uint message, WPARAM wParam, LPARAM lParam)
    {
        const uint WmPaint = 0x000F;
        const uint WmEraseBkgnd = 0x0014;
        const uint WmNcDestroy = 0x0082;
        const uint NcHitTest = 0x0084;
        try
        {
            if (message == NcHitTest) return new LRESULT(-1); // HTTRANSPARENT：点击落到下层窗口
            if (message == WmEraseBkgnd && WindowColors.TryGetValue((nint)hwnd.Value, out var eraseColor))
            {
                PInvoke.GetClientRect(hwnd, out var rect);
                FillWithColor((HDC)(void*)(nint)wParam.Value, in rect, eraseColor);
                return new LRESULT(1);
            }
            if (message == WmPaint)
            {
                var hdc = PInvoke.BeginPaint(hwnd, out var paint);
                if (!hdc.IsNull)
                {
                    try
                    {
                        if (WindowColors.TryGetValue((nint)hwnd.Value, out var paintColor))
                            FillWithColor(hdc, in paint.rcPaint, paintColor);
                    }
                    finally
                    {
                        PInvoke.EndPaint(hwnd, in paint);
                    }
                }
                return new LRESULT(0);
            }
            if (message == WmNcDestroy) WindowColors.TryRemove((nint)hwnd.Value, out _);
        }
        catch
        {
            // 异常不能穿过原生回调边界。
        }
        return PInvoke.DefWindowProc(hwnd, message, wParam, lParam);
    }

    private static void FillWithColor(HDC hdc, in RECT rect, uint bgr)
    {
        var brush = CreateSolidBrush(bgr);
        if (brush == 0) return;
        try
        {
            var target = rect;
            PInvoke.FillRect(hdc, &target, (HBRUSH)(void*)brush);
        }
        finally
        {
            PInvoke.DeleteObject((HGDIOBJ)(void*)brush);
        }
    }

    public void Dispose()
    {
        if (_hwnd.IsNull) return;
        var hwnd = _hwnd;
        _hwnd = default;
        WindowColors.TryRemove((nint)hwnd.Value, out _);
        PInvoke.DestroyWindow(hwnd);
    }

    [LibraryImport("gdi32.dll")] private static partial nint CreateSolidBrush(uint color);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindow(nint window, int command);
}
