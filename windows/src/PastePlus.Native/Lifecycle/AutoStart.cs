using Microsoft.Win32;

namespace PastePlus.Native.Lifecycle;

/// <summary>开机自启：写入当前用户的注册表 Run 键，不需要管理员权限。</summary>
public static class AutoStart
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string ValueName = "PastePlus";

    /// <summary>
    /// 程序路径。Velopack 把程序装在 %LOCALAPPDATA%\PastePlus\current\，升级时替换目录内容，
    /// 路径保持不变，所以升级后自启仍然有效。
    /// </summary>
    private static string? Command => Environment.ProcessPath is { Length: > 0 } path ? $"\"{path}\" --autostart" : null;

    public static bool IsEnabled
    {
        get
        {
            if (Command is not { } command) return false;
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue(ValueName) is string value && value.Equals(command, StringComparison.OrdinalIgnoreCase);
        }
    }

    public static void SetEnabled(bool enabled)
    {
        if (enabled)
        {
            if (Command is not { } command) throw new InvalidOperationException("无法确定当前程序路径");
            using var key = Registry.CurrentUser.CreateSubKey(RunKey);
            key.SetValue(ValueName, command);
        }
        else
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, writable: true);
            key?.DeleteValue(ValueName, throwOnMissingValue: false);
        }
    }
}
