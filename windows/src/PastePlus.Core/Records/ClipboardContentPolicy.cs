namespace PastePlus.Core.Records;

/// <summary>剪贴板里同时有多种格式时按哪一种记录。</summary>
public enum ClipboardContentChoice
{
    None,
    Text,
    Image,
    /// <summary>剪贴板只给了一个图片文件的路径，但它是应用缓存里的图片：读出文件内容按图片记录。</summary>
    ImageFile,
    Files,
}

/// <summary>
/// 与 mac 一样，复制的文件只记路径；但聊天软件（钉钉、微信、QQ 等）复制图片时会同时放一份位图和一个缓存文件路径，
/// 用户复制的是“图片”而不是“文件”。资源管理器复制文件从不附带位图，所以有位图时按图片记录；
/// 只有路径时，单个图片文件且位于临时目录或应用数据目录（应用缓存）里，也按图片记录。
/// </summary>
public static class ClipboardContentPolicy
{
    private static readonly string[] ImageExtensions = [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff"];

    /// <param name="files">CF_HDROP 里的路径，没有时为 null。</param>
    /// <param name="isRichText">Office 复制表格或富文本时会附带一张渲染图，这时应按文本记录。</param>
    /// <param name="cacheFolders">应用缓存所在的目录：%TEMP%、%LOCALAPPDATA%、%APPDATA%。</param>
    public static ClipboardContentChoice Choose(IReadOnlyList<string>? files, bool hasText, bool hasImage, bool isRichText, IReadOnlyList<string> cacheFolders)
    {
        if (files is { Count: > 0 })
        {
            if (hasImage) return ClipboardContentChoice.Image;
            return files.Count == 1 && IsCachedImage(files[0], cacheFolders) ? ClipboardContentChoice.ImageFile : ClipboardContentChoice.Files;
        }
        if (hasText && (!hasImage || isRichText)) return ClipboardContentChoice.Text;
        return hasImage ? ClipboardContentChoice.Image : ClipboardContentChoice.None;
    }

    public static bool IsImageFile(string path) =>
        ImageExtensions.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);

    public static bool IsCachedImage(string path, IReadOnlyList<string> cacheFolders)
    {
        if (!IsImageFile(path) || !Path.IsPathFullyQualified(path)) return false;
        string full;
        try { full = Path.GetFullPath(path); }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException) { return false; }
        foreach (var folder in cacheFolders)
        {
            if (string.IsNullOrEmpty(folder)) continue;
            var root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(folder)) + Path.DirectorySeparatorChar;
            if (full.StartsWith(root, StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }
}
