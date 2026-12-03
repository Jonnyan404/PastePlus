using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using PastePlus.Core.Presentation;

namespace PastePlus.Native.Capture;

/// <summary>
/// 在截图遮罩出现前按 Z 序记录可见窗口及其子窗口，过滤自身、最小化及其他桌面的窗口。
/// 这里只用不发消息的 user32 调用（EnumWindows / EnumChildWindows / GetWindowRect），目标程序卡住也不会拖住截图。
/// </summary>
public static unsafe partial class CaptureWindows
{
    private const int MaximumChildrenPerWindow = 1500;
    private const int MaximumChildren = 6000;

    private sealed class SnapshotState
    {
        public List<CaptureWindowInfo> Windows { get; } = [];
        public int TotalChildren;
    }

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
            if (process == Environment.ProcessId || !IsWindowVisible(window) || IsIconic(window) || IsDesktopHost(window)) return 1;
            if (DwmGetWindowAttribute(window, 14, out int cloaked, sizeof(int)) == 0 && cloaked != 0) return 1;
            if (DwmGetWindowAttribute(window, 9, out WindowRect bounds, Marshal.SizeOf<WindowRect>()) != 0) return 1;
            var region = new CaptureRegion(bounds.Left, bounds.Top, bounds.Right - bounds.Left, bounds.Bottom - bounds.Top);
            if (!region.IsValid) return 1;
            var children = state.TotalChildren < MaximumChildren ? Children(window, region, MaximumChildren - state.TotalChildren) : [];
            state.TotalChildren += children.Count;
            state.Windows.Add(new CaptureWindowInfo(window, process, region, children));
            return 1;
        }
        catch
        {
            return 1;
        }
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

    /// <summary>跳过桌面壁纸宿主（Progman / WorkerW），空桌面时干净回落到全屏吸附（对齐 macOS .excludeDesktopElements）。</summary>
    private static bool IsDesktopHost(nint window)
    {
        Span<char> buffer = stackalloc char[32];
        fixed (char* ptr = buffer)
        {
            var length = GetClassNameW(window, ptr, buffer.Length);
            if (length <= 0) return false;
            var name = buffer[..length];
            return name.SequenceEqual("Progman") || name.SequenceEqual("WorkerW");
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
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetWindowRect(nint window, out WindowRect rect);
    [LibraryImport("dwmapi.dll")] private static partial int DwmGetWindowAttribute(nint window, int attribute, out int value, int size);
    [LibraryImport("dwmapi.dll")] private static partial int DwmGetWindowAttribute(nint window, int attribute, out WindowRect value, int size);
}
