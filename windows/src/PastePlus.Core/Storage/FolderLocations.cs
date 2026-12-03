namespace PastePlus.Core.Storage;

/// <summary>
/// 安装位置与数据位置的规则，安装程序和设置页共用（安装程序以链接源文件的方式编译本文件，不能依赖 Core 的其他类型）。
/// Velopack 的 Setup.exe 遇到非空目录会把整个目录改名后替换，所以选中的文件夹不为空时一律在里面建子文件夹。
/// </summary>
public static class FolderLocations
{
    public const string ProgramFolderName = "PastePlus";
    public const string DataFolderName = "PastePlusData";
    public const string DatabaseFileName = "database.sqlite3";

    /// <summary>HKCU 下保存数据位置的注册表键。值为空或不存在时使用默认的 %LOCALAPPDATA%\PastePlusData。</summary>
    public const string RegistryKey = @"Software\PastePlus";
    public const string DataDirectoryValue = "DataDirectory";
    /// <summary>设置里选了新位置后写入；下次启动、打开数据库之前把数据移过去，成功后改写 <see cref="DataDirectoryValue"/>。</summary>
    public const string PendingDataDirectoryValue = "PendingDataDirectory";

    /// <summary>去掉末尾分隔符的绝对路径，便于比较。</summary>
    public static string Normalize(string path)
    {
        var full = Path.GetFullPath(path.Trim());
        var root = Path.GetPathRoot(full) ?? "";
        return full.Length > root.Length ? full.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) : full;
    }

    /// <summary>
    /// 用户在文件夹选择框里选中的位置 → 实际使用的位置：
    /// 选中整个盘时总是建子文件夹；不存在、为空、名字已经是 <paramref name="folderName"/> 时直接使用，否则在里面建 <paramref name="folderName"/>。
    /// </summary>
    public static string Resolve(string picked, string folderName)
    {
        var path = Normalize(picked);
        if (string.Equals(path, Path.GetPathRoot(path), StringComparison.OrdinalIgnoreCase)) return Path.Combine(path, folderName); // 整个盘
        if (IsMissingOrEmpty(path)) return path;
        if (string.Equals(Path.GetFileName(path), folderName, StringComparison.OrdinalIgnoreCase)) return path;
        return Path.Combine(path, folderName);
    }

    public static bool IsMissingOrEmpty(string path) =>
        TryIsMissingOrEmpty(path, out var empty, out _) && empty;

    private static bool TryIsMissingOrEmpty(string path, out bool isMissingOrEmpty, out string? accessError)
    {
        try
        {
            isMissingOrEmpty = !Directory.Exists(path) || !Directory.EnumerateFileSystemEntries(path).Any();
            accessError = null;
            return true;
        }
        catch (Exception error) when (error is UnauthorizedAccessException or IOException)
        {
            isMissingOrEmpty = false;
            accessError = error.Message;
            return false;
        }
    }

    /// <summary>Velopack 安装目录的标志：根目录里有 Update.exe。</summary>
    public static bool IsProgramInstall(string path) => File.Exists(Path.Combine(path, "Update.exe"));

    public static bool IsDataFolder(string path) => File.Exists(Path.Combine(path, DatabaseFileName));

    public static bool SamePath(string a, string b) =>
        string.Equals(Normalize(a), Normalize(b), StringComparison.OrdinalIgnoreCase);

    /// <summary><paramref name="inner"/> 等于或位于 <paramref name="outer"/> 之内。</summary>
    public static bool IsWithin(string inner, string outer)
    {
        var child = Normalize(inner);
        var parent = Normalize(outer);
        if (string.Equals(child, parent, StringComparison.OrdinalIgnoreCase)) return true;
        var prefix = parent.EndsWith(Path.DirectorySeparatorChar) ? parent : parent + Path.DirectorySeparatorChar;
        return child.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>安装位置的问题；没有问题返回 null。<paramref name="program"/> 必须为空、不存在，或已经装着 PastePlus。</summary>
    public static string? ProgramProblem(string program, string data)
    {
        if (!TryIsMissingOrEmpty(program, out var empty, out var accessError))
            return L($"无法访问 {program}（{accessError}）。请换一个有权限访问的文件夹。", $"Cannot access {program} ({accessError}). Choose a folder you have permission to access.");
        if (!empty && !IsProgramInstall(program))
            return L($"{program} 里已经有其他文件，请选一个空文件夹。", $"{program} already contains other files. Choose an empty folder.");
        if (IsWithin(data, program) || IsWithin(program, data))
            return L("程序和数据不能放在同一个文件夹里：卸载或更新时程序文件夹会被整个替换。", "Program and data cannot share the same folder because the program folder is replaced during updates or uninstall.");
        return null;
    }

    /// <summary>安装时选择的数据位置：为空、不存在，或已经是 PastePlus 的数据（沿用）。</summary>
    public static string? DataProblem(string data)
    {
        if (!TryIsMissingOrEmpty(data, out var empty, out var accessError))
            return L($"无法访问 {data}（{accessError}）。请换一个有权限访问的文件夹。", $"Cannot access {data} ({accessError}). Choose a folder you have permission to access.");
        if (!empty && !IsDataFolder(data))
            return L($"{data} 里已经有其他文件，请选一个空文件夹。", $"{data} already contains other files. Choose an empty folder.");
        return null;
    }

    /// <summary>设置里把数据从 <paramref name="source"/> 移到 <paramref name="target"/> 之前的检查；没有问题返回 null。</summary>
    public static string? MoveProblem(string source, string target)
    {
        if (SamePath(source, target)) return L("新位置与当前位置相同。", "The new location is the same as the current location.");
        if (IsWithin(target, source)) return L("新位置不能放在当前数据文件夹里面。", "The new location cannot be inside the current data folder.");
        if (IsWithin(source, target)) return L("新位置不能是当前数据文件夹的上级文件夹。", "The new location cannot be a parent of the current data folder.");
        if (!TryIsMissingOrEmpty(target, out var empty, out var accessError))
            return L($"无法访问 {target}（{accessError}）。请换一个有权限访问的文件夹。", $"Cannot access {target} ({accessError}). Choose a folder you have permission to access.");
        if (!empty) return L($"{target} 里已经有文件，请选一个空文件夹。", $"{target} already contains files. Choose an empty folder.");
        return null;
    }

    /// <summary>
    /// 把 <paramref name="source"/> 的全部内容复制到 <paramref name="target"/>，逐个核对大小后再删除旧文件夹。
    /// 复制失败时删掉复制了一半的新文件夹并抛出异常，旧数据保持不动。
    /// </summary>
    public static void MoveContents(string source, string target)
    {
        var problem = MoveProblem(source, target);
        if (problem is not null) throw new IOException(problem);
        Directory.CreateDirectory(target);
        if (!Directory.Exists(source)) return;
        try
        {
            CopyDirectory(source, target);
            VerifyDirectory(source, target, source);
        }
        catch
        {
            try { Directory.Delete(target, recursive: true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            throw;
        }
        try { Directory.Delete(source, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // 新位置已完整可用；旧文件夹删不掉（例如被资源管理器占用）不影响使用，留给用户手动删除。
        }
    }

    /// <summary>
    /// 先试写一个临时文件确认有权限（例如 Program Files 普通用户写不进去），免得安装或移动到一半才失败。
    /// 为试写新建的文件夹在结束时删掉，原本就有的文件夹保持不动。
    /// </summary>
    public static bool CanWrite(string folder, out string reason)
    {
        var created = !Directory.Exists(folder);
        try
        {
            Directory.CreateDirectory(folder);
            var probe = Path.Combine(folder, $".pasteplus-{Guid.NewGuid():N}");
            File.WriteAllText(probe, "");
            File.Delete(probe);
            reason = "";
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            reason = error.Message;
            return false;
        }
        finally
        {
            try { if (created && Directory.Exists(folder) && IsMissingOrEmpty(folder)) Directory.Delete(folder); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static void CopyDirectory(string source, string target)
    {
        if (File.GetAttributes(source).HasFlag(FileAttributes.ReparsePoint)) return;
        Directory.CreateDirectory(target);
        foreach (var file in Directory.EnumerateFiles(source))
        {
            if (File.GetAttributes(file).HasFlag(FileAttributes.ReparsePoint)) continue;
            File.Copy(file, Path.Combine(target, Path.GetFileName(file)), overwrite: false);
        }
        foreach (var directory in Directory.EnumerateDirectories(source))
        {
            if (File.GetAttributes(directory).HasFlag(FileAttributes.ReparsePoint)) continue;
            CopyDirectory(directory, Path.Combine(target, Path.GetFileName(directory)));
        }
    }

    private static void VerifyDirectory(string source, string target, string rootSource)
    {
        if (File.GetAttributes(source).HasFlag(FileAttributes.ReparsePoint)) return;
        foreach (var file in Directory.EnumerateFiles(source))
        {
            if (File.GetAttributes(file).HasFlag(FileAttributes.ReparsePoint)) continue;
            var copy = Path.Combine(target, Path.GetFileName(file));
            if (!File.Exists(copy) || new FileInfo(copy).Length != new FileInfo(file).Length)
                throw new IOException(L($"复制后核对失败：{Path.GetRelativePath(rootSource, file)}", $"Verification failed after copying: {Path.GetRelativePath(rootSource, file)}"));
        }
        foreach (var directory in Directory.EnumerateDirectories(source))
        {
            if (File.GetAttributes(directory).HasFlag(FileAttributes.ReparsePoint)) continue;
            VerifyDirectory(directory, Path.Combine(target, Path.GetFileName(directory)), rootSource);
        }
    }
}
