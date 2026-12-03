using PastePlus.Core.Diagnostics;

namespace PastePlus.Core.Storage;

/// <summary>
/// 用户导出 / 保存目录解析：优先使用已配置目录（不存在时自动创建），
/// 若路径无效、被同名文件占用或不可写，静默回落到系统默认下载目录，不阻塞保存操作。
/// </summary>
public static class ExportDirectory
{
    public static string Resolve(string? configuredPath, string fallbackDirectory)
    {
        if (TryPrepareWritable(configuredPath) is { } resolved) return resolved;

        var fallback = NormalizeOrOriginal(fallbackDirectory);
        try { Directory.CreateDirectory(fallback); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or PathTooLongException)
        {
            Log.Warn($"创建默认保存目录失败（{fallback}）：{error.Message}");
        }
        return fallback;
    }

    public static bool IsDefault(string resolvedDirectory, string fallbackDirectory)
    {
        try { return FolderLocations.SamePath(resolvedDirectory, fallbackDirectory); }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return string.Equals(resolvedDirectory, fallbackDirectory, StringComparison.OrdinalIgnoreCase);
        }
    }

    public static string DisplayFolderName(string directory)
    {
        var trimmed = directory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        var name = Path.GetFileName(trimmed);
        return string.IsNullOrWhiteSpace(name) ? directory : name;
    }

    private static string? TryPrepareWritable(string? candidate)
    {
        if (string.IsNullOrWhiteSpace(candidate)) return null;
        var trimmed = candidate.Trim();
        if (trimmed.Contains('\0')) return null;

        string full;
        try
        {
            if (!Path.IsPathFullyQualified(trimmed)) return null;
            full = FolderLocations.Normalize(trimmed);
        }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            Log.Warn($"自定义保存路径无效（{trimmed}），回落默认目录：{error.Message}");
            return null;
        }

        if (File.Exists(full))
        {
            Log.Warn($"自定义保存路径指向已存在的文件（{full}），回落默认目录。");
            return null;
        }

        var existed = Directory.Exists(full);
        try
        {
            Directory.CreateDirectory(full);
            var probe = Path.Combine(full, $".pasteplus-write-{Guid.NewGuid():N}");
            using (var stream = new FileStream(probe, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.WriteByte(0);
            }
            File.Delete(probe);
            return full;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException or PathTooLongException)
        {
            Log.Warn($"自定义保存目录不可用（{full}），回落默认目录：{error.Message}");
            if (!existed)
            {
                try
                {
                    if (Directory.Exists(full) && !Directory.EnumerateFileSystemEntries(full).Any())
                        Directory.Delete(full);
                }
                catch (Exception cleanupError) when (cleanupError is IOException or UnauthorizedAccessException) { }
            }
            return null;
        }
    }

    private static string NormalizeOrOriginal(string directory)
    {
        try { return FolderLocations.Normalize(directory); }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return directory;
        }
    }
}
