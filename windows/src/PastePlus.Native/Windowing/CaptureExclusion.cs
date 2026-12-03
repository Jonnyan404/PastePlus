using System.Runtime.InteropServices;

namespace PastePlus.Native.Windowing;

public static partial class CaptureExclusion
{
    /// <summary>Windows 10 2004+ 原生排除录屏控制条，避免闪烁或把控制条录进选区。</summary>
    /// <remarks>CI 截图检查（scripts/ci/ui-snapshots.ps1）设置 PASTEPLUS_CAPTURE_VISIBLE=1，让这些窗口能被截到。</remarks>
    public static bool Exclude(nint window) =>
        Environment.GetEnvironmentVariable("PASTEPLUS_CAPTURE_VISIBLE") == "1" || SetWindowDisplayAffinity(window, 0x11);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetWindowDisplayAffinity(nint window, uint affinity);
}
