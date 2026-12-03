using PastePlus.Core.Records;

namespace PastePlus.Core.Presentation;

/// <summary>一个路径的事实：卡片出现时在后台读取（网络盘可能很慢），复制时从不读。</summary>
public readonly record struct FileItemInfo(bool Exists, bool IsDirectory, long? Bytes);

/// <summary>
/// 文件卡片头部显示的内容（mac FileRecordSummary）：具体类型（“PDF”“文件夹”“多个项目”）、总大小、是否有文件已不存在。
/// </summary>
public sealed record FileRecordSummary(string TypeTitle, string? SizeText, bool IsMissing, bool FirstExists)
{
    /// <summary>最多看前 50 个路径。<paramref name="info"/> 读取单个路径的信息（测试里可替换）。</summary>
    public static FileRecordSummary For(IReadOnlyList<string> paths, Func<string, FileItemInfo> info)
    {
        var infos = paths.Take(50).Select(path => (Path: path, Info: info(path))).ToList();
        var existing = infos.Where(item => item.Info.Exists).ToList();
        if (existing.Count == 0) return new(L("文件已不存在", "File not found"), null, IsMissing: true, FirstExists: false);
        static string Label((string Path, FileItemInfo Info) entry)
        {
            if (entry.Info.IsDirectory) return L("文件夹", "Folder");
            // 简短、不分语言的标签（GIF、MP4、PDF）；没有扩展名时写“文件”。
            var extension = System.IO.Path.GetExtension(entry.Path).TrimStart('.').ToUpperInvariant();
            return extension.Length > 0 ? extension : L("文件", "File");
        }
        var labels = existing.Select(Label).Distinct().ToList();
        var bytes = existing.Where(item => !item.Info.IsDirectory).Sum(item => item.Info.Bytes ?? 0);
        return new(labels.Count == 1 ? labels[0] : L("多个项目", "Multiple items"), bytes > 0 ? ClipboardRecordFactory.FormatBytes(bytes) : null,
            IsMissing: existing.Count < infos.Count, FirstExists: infos[0].Info.Exists);
    }

    /// <summary>读取本机路径的信息；出错按不存在处理。</summary>
    public static FileItemInfo Read(string path)
    {
        try
        {
            if (Directory.Exists(path)) return new(true, true, null);
            var file = new FileInfo(path);
            return file.Exists ? new(true, false, file.Length) : new(false, false, null);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {
            return new(false, false, null);
        }
    }
}
