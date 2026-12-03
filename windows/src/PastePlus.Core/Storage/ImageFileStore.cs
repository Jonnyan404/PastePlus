namespace PastePlus.Core.Storage;

/// <summary>
/// Images 目录下的内容寻址文件：文件名就是内容哈希，同一张图只存一份，写入后不再修改。
/// </summary>
public sealed class ImageFileStore(string directory)
{
    public string Directory { get; } = Path.GetFullPath(directory);

    /// <summary>写入图片，已存在则跳过。返回 true 表示本次新写了文件。</summary>
    public bool Write(string fileName, byte[] content)
    {
        var path = Resolve(fileName) ?? throw new ArgumentException("文件名无效", nameof(fileName));
        if (File.Exists(path)) return false;

        System.IO.Directory.CreateDirectory(Directory);
        // 先写临时文件再改名，避免进程中途退出时留下半个文件。
        var temporary = path + ".tmp-" + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temporary, content);
            try
            {
                File.Move(temporary, path);
            }
            catch (IOException) when (File.Exists(path))
            {
                return false; // 另一个线程刚好写了同一张图
            }
            return true;
        }
        finally
        {
            try { if (File.Exists(temporary)) File.Delete(temporary); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    public long SizeOf(string fileName)
    {
        var path = Resolve(fileName);
        return path is not null && File.Exists(path) ? new FileInfo(path).Length : 0;
    }

    public void Delete(string fileName)
    {
        var path = Resolve(fileName);
        if (path is not null && File.Exists(path)) File.Delete(path);
    }

    /// <summary>把相对文件名解析为完整路径；试图跳出 Images 目录的路径返回 null。</summary>
    public string? Resolve(string fileName)
    {
        if (string.IsNullOrWhiteSpace(fileName)
            || fileName is "." or ".."
            || fileName.IndexOfAny(['/', '\\']) >= 0)
        {
            return null;
        }
        try
        {
            var full = Path.GetFullPath(Path.Combine(Directory, fileName));
            var prefix = Directory.EndsWith(Path.DirectorySeparatorChar) ? Directory : Directory + Path.DirectorySeparatorChar;
            return full.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) ? full : null;
        }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return null;
        }
    }
}
