using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using PastePlus.Core.Presentation;

namespace PastePlus.Native.Capture;

/// <summary>
/// 在截图遮罩出现前按 Z 序记录可见窗口及其子窗口，过滤自身、最小化、其他桌面、点击穿透 / 全透明的覆盖层窗口。
/// 这里只用不发消息的 user32 调用（EnumWindows / EnumChildWindows / GetWindowRect），目标程序卡住也不会拖住截图，
/// 可以放在后台线程上和冻结画面并行执行。
/// </summary>
public static unsafe partial class CaptureWindows
{
    private const int MaximumChildrenPerWindow = 1500;
    private const int MaximumChildren = 6000;
    private const int GwlStyle = -16;
    private const int GwlExStyle = -20;
    private const long WsExTransparent = 0x00000020;
    private const long WsExLayered = 0x00080000;
    private const uint LwaAlpha = 0x00000002;
    private const long BsTypeMask = 0x0000000F;
    private const long BsGroupBox = 0x00000007;

    private sealed class SnapshotState
    {
        public List<CaptureWindowInfo> Windows { get; } = [];
        public int TotalChildren;
    }

    /// <summary>
    /// <see cref="Indexes"/>：子窗口句柄 → 在 <see cref="Children"/> 里的下标；被过滤掉的子窗口映射到它父窗口的下标，
    /// 这样它的后代仍然挂在正确的祖先下面。
    /// </summary>
    private sealed class ChildrenState(CaptureRegion bounds, int limit, Dictionary<nint, int> indexes, List<CaptureChildWindow> children)
    {
        public CaptureRegion Bounds { get; } = bounds;
        public int Limit { get; } = limit;
        public Dictionary<nint, int> Indexes { get; } = indexes;
        public List<CaptureChildWindow> Children { get; } = children;
    }

    public static IReadOnlyList<CaptureWindowInfo> Snapshot()
    {
        var state = new SnapshotState();
        var handle = GCHandle.Alloc(state);
        try
        {
            EnumWindows(&OnEnumWindow, GCHandle.ToIntPtr(handle));
        }
        finally
        {
            handle.Free();
        }
        return state.Windows;
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static int OnEnumWindow(nint window, nint parameter)
    {
        try
        {
            if (GCHandle.FromIntPtr(parameter).Target is not SnapshotState state) return 0;
            GetWindowThreadProcessId(window, out var process);
            if (process == Environment.ProcessId || !IsWindowVisible(window) || IsIconic(window)) return 1;
            Span<char> buffer = stackalloc char[128];
            var className = ClassName(window, buffer);
            if (className.SequenceEqual("Progman") || className.SequenceEqual("WorkerW")) return 1;
            if (IsClickThroughOverlay(window)) return 1;
            if (DwmGetWindowAttribute(window, 14, out int cloaked, sizeof(int)) == 0 && cloaked != 0) return 1;
            CaptureRegion region;
            if (DwmGetWindowAttribute(window, 9, out WindowRect bounds, Marshal.SizeOf<WindowRect>()) == 0)
                region = new CaptureRegion(bounds.Left, bounds.Top, bounds.Right - bounds.Left, bounds.Bottom - bounds.Top);
            else if (GetWindowRect(window, out var fallback))
                region = new CaptureRegion(fallback.Left, fallback.Top, fallback.Right - fallback.Left, fallback.Bottom - fallback.Top);
            else return 1;
            if (!region.IsValid) return 1;
            var children = state.TotalChildren < MaximumChildren ? Children(window, region, MaximumChildren - state.TotalChildren) : [];
            state.TotalChildren += children.Count;
            state.Windows.Add(new CaptureWindowInfo(window, process, region, children, className.ToString()));
            return 1;
        }
        catch
        {
            return 1;
        }
    }

    /// <summary>
    /// 点击穿透（WS_EX_TRANSPARENT + WS_EX_LAYERED）或整窗透明度为 0 的分层窗口：游戏 / 录屏 / 输入法覆盖层，
    /// 用户看不见也点不到，不能挡在吸附命中的最上层。用 UpdateLayeredWindow 的分层窗口查不到透明度，保留。
    /// </summary>
    private static bool IsClickThroughOverlay(nint window)
    {
        var exStyle = (long)GetWindowLongPtrW(window, GwlExStyle);
        if ((exStyle & WsExLayered) == 0) return false;
        if ((exStyle & WsExTransparent) != 0) return true;
        return GetLayeredWindowAttributes(window, out _, out var alpha, out var flags) && (flags & LwaAlpha) != 0 && alpha == 0;
    }

    /// <summary>EnumChildWindows 先序遍历所有后代；父窗口不可见或不在列表里时，它的子窗口也跳过。</summary>
    private static List<CaptureChildWindow> Children(nint window, CaptureRegion bounds, int budget)
    {
        var children = new List<CaptureChildWindow>();
        var indexes = new Dictionary<nint, int> { [window] = -1 };
        var limit = Math.Min(budget, MaximumChildrenPerWindow);
        var state = new ChildrenState(bounds, limit, indexes, children);
        var handle = GCHandle.Alloc(state);
        try
        {
            EnumChildWindows(window, &OnEnumChildWindow, GCHandle.ToIntPtr(handle));
        }
        finally
        {
            handle.Free();
        }
        return children;
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static int OnEnumChildWindow(nint child, nint parameter)
    {
        try
        {
            if (GCHandle.FromIntPtr(parameter).Target is not ChildrenState state) return 0;
            if (state.Children.Count >= state.Limit) return 0;
            if (!IsWindowVisible(child) || !state.Indexes.TryGetValue(GetAncestor(child, 1), out var parent)) return 1;
            // GPU 交换链、输入转发、分组框这类子窗口不含可吸附的界面：不记录，但让它的后代挂到它的父窗口下。
            if (IsIgnoredChild(child))
            {
                state.Indexes[child] = parent;
                return 1;
            }
            if (!GetWindowRect(child, out var rect)) return 1;
            var region = new CaptureRegion(rect.Left, rect.Top, rect.Right - rect.Left, rect.Bottom - rect.Top);
            if (!region.IsValid || CaptureElementPolicy.Intersect(region, state.Bounds) is null) return 1;
            state.Indexes[child] = state.Children.Count;
            state.Children.Add(new CaptureChildWindow(child, parent, region));
            return 1;
        }
        catch
        {
            return 1;
        }
    }

    private static bool IsIgnoredChild(nint child)
    {
        Span<char> buffer = stackalloc char[128];
        var className = ClassName(child, buffer);
        if (className.Length == 0) return false;
        if (CaptureElementPolicy.IsIgnoredChildWindowClass(className)) return true;
        // 分组框（BS_GROUPBOX）是盖在一组控件上的透明框，命中它会挡住里面兄弟层级的按钮。
        return className.Equals("Button", StringComparison.OrdinalIgnoreCase)
            && ((long)GetWindowLongPtrW(child, GwlStyle) & BsTypeMask) == BsGroupBox;
    }

    private static ReadOnlySpan<char> ClassName(nint window, Span<char> buffer)
    {
        fixed (char* ptr = buffer)
        {
            var length = GetClassNameW(window, ptr, buffer.Length);
            return length > 0 ? buffer[..length] : [];
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WindowRect { public int Left, Top, Right, Bottom; }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EnumWindows(delegate* unmanaged[Stdcall]<nint, nint, int> callback, nint parameter);
    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EnumChildWindows(nint parent, delegate* unmanaged[Stdcall]<nint, nint, int> callback, nint parameter);
    [LibraryImport("user32.dll")] private static partial uint GetWindowThreadProcessId(nint window, out uint process);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsWindowVisible(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsIconic(nint window);
    [LibraryImport("user32.dll")] private static partial int GetClassNameW(nint window, char* className, int maxCount);
    [LibraryImport("user32.dll")] private static partial nint GetAncestor(nint window, uint flags);
    [LibraryImport("user32.dll")] private static partial nint GetWindowLongPtrW(nint window, int index);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetLayeredWindowAttributes(nint window, out uint colorKey, out byte alpha, out uint flags);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetWindowRect(nint window, out WindowRect rect);
    [LibraryImport("dwmapi.dll")] private static partial int DwmGetWindowAttribute(nint window, int attribute, out int value, int size);
    [LibraryImport("dwmapi.dll")] private static partial int DwmGetWindowAttribute(nint window, int attribute, out WindowRect value, int size);
}
