using System.Text;
using PastePlus.Core.Models;

namespace PastePlus.Core.Records;

/// <summary>导出原始历史内容，不覆盖已有文件。</summary>
public static class ClipboardRecordExport
{
    public static string Save(ClipboardRecord record, string? imagePath, string directory)
    {
        if (record.Kind == ClipboardKind.File) return SaveFiles(record, directory);
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, $".PastePlus-{Guid.NewGuid():N}.tmp");
        try
        {
            var extension = record.Kind == ClipboardKind.Image ? ".png" : ".txt";
            if (record.Kind == ClipboardKind.Image)
            {
                if (imagePath is null) throw new FileNotFoundException(L("图片文件已不存在", "Image file no longer exists"));
                File.Copy(imagePath, temporary);
            }
            else File.WriteAllText(temporary, record.Text ?? record.UrlString ?? record.Preview, new UTF8Encoding(false));

            for (var suffix = 0; ; suffix++)
            {
                var name = $"PastePlus-{record.Id:D}" + (suffix == 0 ? "" : $"-{suffix}") + extension;
                var destination = Path.Combine(directory, name);
                try
                {
                    File.Move(temporary, destination, overwrite: false);
                    return destination;
                }
                catch (IOException) when (File.Exists(destination)) { }
            }
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    /// <summary>直接导出原始 PNG 字节（用于未关联历史记录的钉图），不覆盖已有文件。</summary>
    public static string SavePng(byte[] png, string directory, DateTimeOffset? now = null)
    {
        ArgumentNullException.ThrowIfNull(png);
        if (png.Length == 0) throw new ArgumentException(L("图片内容为空", "Image content is empty"), nameof(png));
        Directory.CreateDirectory(directory);
        var temporary = Path.Combine(directory, $".PastePlus-{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllBytes(temporary, png);
            var stamp = (now ?? DateTimeOffset.Now).ToLocalTime().ToString("yyyyMMdd-HHmmss", System.Globalization.CultureInfo.InvariantCulture);
            for (var suffix = 0; ; suffix++)
            {
                var name = $"PastePlus-{stamp}" + (suffix == 0 ? "" : $"-{suffix}") + ".png";
                var destination = Path.Combine(directory, name);
                try
                {
                    File.Move(temporary, destination, overwrite: false);
                    return destination;
                }
                catch (IOException) when (File.Exists(destination)) { }
            }
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static string SaveFiles(ClipboardRecord record, string directory)
    {
        var sources = record.FilePaths;
        if (sources.Length == 0 || sources.Any(path => !File.Exists(path) && !Directory.Exists(path))) throw new FileNotFoundException(L("文件已不存在", "File no longer exists"));
        var fullDirectory = Path.GetFullPath(directory).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        if (sources.Any(source => Directory.Exists(source) && fullDirectory.StartsWith(Path.GetFullPath(source).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)))
            throw new IOException(L("不能把文件夹下载到它自身内部，请选择其他下载位置", "Cannot download a folder into itself. Choose a different location."));
        Directory.CreateDirectory(directory);
        var staging = Path.Combine(directory, ".PastePlus-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(staging);
        try
        {
            foreach (var source in sources)
            {
                if (File.GetAttributes(source).HasFlag(FileAttributes.ReparsePoint)) throw new IOException(L("暂不下载符号链接，请在资源管理器中复制", "Symbolic links are not downloaded. Copy them in File Explorer instead."));
                var name = Path.GetFileName(source.TrimEnd(Path.DirectorySeparatorChar));
                if (string.IsNullOrEmpty(name)) throw new IOException(L("不能下载整个磁盘根目录", "Cannot download an entire drive root."));
                var target = Path.Combine(staging, name);
                for (var suffix = 1; File.Exists(target) || Directory.Exists(target); suffix++) target = Path.Combine(staging, $"{Path.GetFileNameWithoutExtension(name)}-{suffix}{Path.GetExtension(name)}");
                if (Directory.Exists(source)) CopyDirectory(source, target); else File.Copy(source, target);
            }
            for (var suffix = 0; ; suffix++)
            {
                var name = "PastePlus-files-" + record.Id.ToString("N") + (suffix == 0 ? "" : $"-{suffix}");
                var destination = Path.Combine(directory, name);
                if (Directory.Exists(destination) || File.Exists(destination)) continue;
                try
                {
                    Directory.Move(staging, destination);
                    return destination;
                }
                catch (IOException) when (Directory.Exists(destination) || File.Exists(destination)) { }
            }
        }
        finally
        {
            try { if (Directory.Exists(staging)) Directory.Delete(staging, recursive: true); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static void CopyDirectory(string source, string destination)
    {
        if (File.GetAttributes(source).HasFlag(FileAttributes.ReparsePoint)) throw new IOException(L("暂不下载符号链接或目录联接，请在资源管理器中复制", "Symbolic links and junctions are not downloaded. Copy them in File Explorer instead."));
        Directory.CreateDirectory(destination);
        foreach (var path in Directory.EnumerateFileSystemEntries(source))
        {
            if (File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint)) throw new IOException(L("目录含符号链接或目录联接，请在资源管理器中复制", "Folder contains symbolic links or junctions. Copy it in File Explorer instead."));
            var target = Path.Combine(destination, Path.GetFileName(path));
            if (Directory.Exists(path)) CopyDirectory(path, target); else File.Copy(path, target);
        }
    }
}
