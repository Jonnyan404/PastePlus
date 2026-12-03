using System.Diagnostics;

namespace PastePlus.App;

public static class AppInfo
{
    /// <summary>设置页显示的版本，格式与 mac 版一致：v0.1.0 (1)。</summary>
    public static string VersionLabel
    {
        get
        {
            var info = FileVersionInfo.GetVersionInfo(Environment.ProcessPath!);
            return $"v{info.FileMajorPart}.{info.FileMinorPart}.{info.FileBuildPart} ({info.FilePrivatePart})";
        }
    }

    /// <summary>通知里用的版本号：0.9.9。</summary>
    public static string Version
    {
        get
        {
            var info = FileVersionInfo.GetVersionInfo(Environment.ProcessPath!);
            return $"{info.FileMajorPart}.{info.FileMinorPart}.{info.FileBuildPart}";
        }
    }

    public static string IconPath => Path.Combine(AppContext.BaseDirectory, "Assets", "PastePlus.ico");
}
