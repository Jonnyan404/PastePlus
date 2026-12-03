using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using PastePlus.Core.Localization;
using PastePlus.Core.Storage;
using PastePlus.Native.Windowing;

namespace PastePlus.Installer;

/// <summary>
/// 安装流程：确定程序位置和数据位置 → 记下数据位置（HKCU\Software\PastePlus）→ 运行内嵌的 Velopack Setup.exe --installto。
/// 默认放在第一个非系统盘（例如 D:\PastePlus 和 D:\PastePlusData），没有其他盘时才用 %LOCALAPPDATA%。
/// 命令行：--silent --installto &lt;程序位置&gt; --datadir &lt;数据位置&gt;，用于自动化验证。
/// </summary>
internal static partial class Program
{
    private static string Title => L("安装 PastePlus", "Install PastePlus");
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\PastePlus";
    private const int InstallButton = 100;
    private const int ChangeProgramButton = 101;
    private const int ChangeDataButton = 102;

    private static readonly string LocalAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    private static readonly string DefaultProgram = Path.Combine(LocalAppData, FolderLocations.ProgramFolderName);
    private static readonly string DefaultData = Path.Combine(LocalAppData, FolderLocations.DataFolderName);
    private static readonly string LogPath = Path.Combine(Path.GetTempPath(), "PastePlus-Setup.log");

    [STAThread]
    private static int Main(string[] args)
    {
        AppLocalization.SetPreference((GetUserDefaultUILanguage() & 0x03FF) == 0x0004 ? AppLanguage.ZhHans : AppLanguage.En);
        _ = CoInitializeEx(0, 0x2); // 单线程套间，文件夹选择框需要
        var silent = args.Contains("--silent", StringComparer.OrdinalIgnoreCase);
        try
        {
            return Run(silent, Argument(args, "--installto"), Argument(args, "--datadir"));
        }
        catch (Exception error)
        {
            Log($"安装失败：{error}");
            if (!silent) MessageBoxes.Error(0, Title, L($"安装失败：{error.Message}\n\n详细信息：{LogPath}", $"Installation failed: {error.Message}\n\nDetails: {LogPath}"));
            return 1;
        }
    }

    private static int Run(bool silent, string? installTo, string? dataDir)
    {
        var normalizedInstallTo = installTo is null ? null : TryNormalize(installTo);
        if (installTo is not null && normalizedInstallTo is null)
        {
            var message = L($"无效的安装路径：{installTo}", $"Invalid installation path: {installTo}");
            Log(message);
            if (!silent) MessageBoxes.Error(0, Title, message);
            return 2;
        }
        var normalizedDataDir = dataDir is null ? null : TryNormalize(dataDir);
        if (dataDir is not null && normalizedDataDir is null)
        {
            var message = L($"无效的数据路径：{dataDir}", $"Invalid data path: {dataDir}");
            Log(message);
            if (!silent) MessageBoxes.Error(0, Title, message);
            return 2;
        }

        var existingProgram = ExistingProgram();
        var existingData = ExistingData();
        var program = normalizedInstallTo ?? existingProgram ?? SuggestedProgram();
        var data = normalizedDataDir ?? existingData ?? SuggestedData(program);
        var dataChosen = normalizedDataDir is not null || existingData is not null;
        Log($"开始安装：程序 {program}，数据 {data}，已安装 {existingProgram ?? "无"}，已有数据 {existingData ?? "无"}");

        if (silent)
        {
            if (Problem(program, data) is { } problem) { Log(problem); return 2; }
            return Install(program, data, silent: true);
        }

        while (true)
        {
            var buttons = new List<TaskDialog.Button> { new(InstallButton, L("安装\n安装完成后自动打开 PastePlus", "Install\nLaunch PastePlus automatically after installation")) };
            if (existingProgram is null) buttons.Add(new(ChangeProgramButton, L("更改程序位置…", "Change Program Folder…")));
            if (existingData is null) buttons.Add(new(ChangeDataButton, L("更改数据位置…", "Change Data Folder…")));
            var notes = new List<string>();
            if (existingProgram is not null) notes.Add(L("PastePlus 已经安装在这里，会直接更新。要换位置，请先在 Windows 设置 › 应用 中卸载。", "PastePlus is already installed here and will be updated in place. To move it, uninstall first in Windows Settings › Apps."));
            if (existingData is not null) notes.Add(L("沿用已有的数据。要换位置，安装后在 PastePlus 设置 › 历史与存储 › 数据位置 中更改。", "Existing data will be kept. To move it later, go to PastePlus Settings › History & Storage › Data Location."));

            var choice = TaskDialog.Show(Title, L("选择 PastePlus 的安装位置", "Choose where to install PastePlus"),
                L($"程序位置：{program}\n数据位置：{data}\n\n数据包括历史记录、图片、待办和设置，与程序分开存放，更新或卸载程序都不会删除。",
                  $"Program folder: {program}\nData folder: {data}\n\nData includes history, images, todos, and settings. It is stored separately and preserved across updates or uninstall."),
                notes.Count > 0 ? string.Join("\n", notes) : null, buttons, InstallButton);
            switch (choice)
            {
                case InstallButton:
                    if (Problem(program, data) is { } problem)
                    {
                        MessageBoxes.Warn(0, Title, problem);
                        continue;
                    }
                    return Install(program, data, silent: false);
                case ChangeProgramButton:
                    if (FolderDialog.Choose(0, L("选择程序位置", "Choose Program Folder"), ParentOf(program), L("安装到这里", "Install Here")) is { } pickedProgram)
                    {
                        program = FolderLocations.Resolve(pickedProgram, FolderLocations.ProgramFolderName);
                        if (!dataChosen) data = SuggestedData(program); // 数据默认跟着程序放在同一个盘
                    }
                    continue;
                case ChangeDataButton:
                    if (FolderDialog.Choose(0, L("选择数据位置", "Choose Data Folder"), ParentOf(data), L("保存到这里", "Save Here")) is { } pickedData)
                    {
                        data = FolderLocations.Resolve(pickedData, FolderLocations.DataFolderName);
                        dataChosen = true;
                    }
                    continue;
                default:
                    Log("用户取消安装");
                    return 0;
            }
        }
    }

    private static string? Problem(string program, string data)
    {
        if (FolderLocations.ProgramProblem(program, data) is { } programProblem) return programProblem;
        if (FolderLocations.DataProblem(data) is { } dataProblem) return dataProblem;
        if (!FolderLocations.CanWrite(program, out var programReason))
            return L($"没有写入 {program} 的权限（{programReason}）。请换一个文件夹，不要选 Program Files 等系统目录。", $"No write permission for {program} ({programReason}). Choose another folder outside protected system directories like Program Files.");
        if (!FolderLocations.CanWrite(data, out var dataReason))
            return L($"没有写入 {data} 的权限（{dataReason}）。请换一个文件夹。", $"No write permission for {data} ({dataReason}). Choose another folder.");
        return null;
    }

    private static int Install(string program, string data, bool silent)
    {
        using var payload = typeof(Program).Assembly.GetManifestResourceStream("Setup.exe")
            ?? throw new InvalidOperationException(L("安装包不完整，请重新下载。", "Installer package is incomplete. Please download it again."));

        var dataPreExisted = Directory.Exists(data);
        var hadPreviousValue = false;
        object? previousValue = null;
        RegistryValueKind previousKind = RegistryValueKind.String;
        using (var existingKey = Registry.CurrentUser.OpenSubKey(FolderLocations.RegistryKey))
        {
            if (existingKey is not null && existingKey.GetValueNames().Contains(FolderLocations.DataDirectoryValue, StringComparer.OrdinalIgnoreCase))
            {
                hadPreviousValue = true;
                previousValue = existingKey.GetValue(FolderLocations.DataDirectoryValue, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                previousKind = existingKey.GetValueKind(FolderLocations.DataDirectoryValue);
            }
        }

        void RollbackDataSetup()
        {
            try
            {
                using var key = Registry.CurrentUser.CreateSubKey(FolderLocations.RegistryKey);
                if (hadPreviousValue && previousValue is not null)
                    key.SetValue(FolderLocations.DataDirectoryValue, previousValue, previousKind);
                else
                    key.DeleteValue(FolderLocations.DataDirectoryValue, throwOnMissingValue: false);
            }
            catch (Exception error) when (error is UnauthorizedAccessException or IOException or System.Security.SecurityException)
            {
                Log($"回滚数据路径注册表失败：{error.Message}");
            }

            if (!dataPreExisted && Directory.Exists(data) && FolderLocations.IsMissingOrEmpty(data))
            {
                try { Directory.Delete(data, recursive: false); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            }
        }

        // 先记下数据位置：Velopack 装完会立即启动 PastePlus，它启动时就要读到这里。
        Directory.CreateDirectory(data);
        using (var key = Registry.CurrentUser.CreateSubKey(FolderLocations.RegistryKey))
        {
            if (FolderLocations.SamePath(data, DefaultData)) key.DeleteValue(FolderLocations.DataDirectoryValue, throwOnMissingValue: false);
            else key.SetValue(FolderLocations.DataDirectoryValue, data, RegistryValueKind.String);
        }

        var setup = Path.Combine(Path.GetTempPath(), $"PastePlus-Setup-{Guid.NewGuid():N}.exe");
        try
        {
            using (var file = File.Create(setup)) payload.CopyTo(file);
            var start = new ProcessStartInfo(setup) { UseShellExecute = false };
            start.ArgumentList.Add("--installto");
            start.ArgumentList.Add(program);
            if (silent) start.ArgumentList.Add("--silent");
            using var process = Process.Start(start) ?? throw new InvalidOperationException(L("无法启动安装器。", "Unable to launch the installer."));
            process.WaitForExit();
            Log($"Velopack 安装器退出，代码 {process.ExitCode}");
            if (process.ExitCode != 0)
            {
                RollbackDataSetup();
                if (!silent) MessageBoxes.Error(0, Title, L($"安装没有完成（代码 {process.ExitCode}）。\n\n详细信息：{LogPath}", $"Installation did not complete (exit code {process.ExitCode}).\n\nDetails: {LogPath}"));
                return process.ExitCode;
            }
            return 0;
        }
        catch
        {
            RollbackDataSetup();
            throw;
        }
        finally
        {
            try { File.Delete(setup); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    /// <summary>已经安装过时沿用原位置：同一个程序装两份会互相覆盖卸载信息。</summary>
    private static string? ExistingProgram()
    {
        using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
        if (key?.GetValue("InstallLocation") is string { Length: > 0 } location &&
            TryNormalize(location) is { } normalized &&
            FolderLocations.IsProgramInstall(normalized))
            return normalized;
        return FolderLocations.IsProgramInstall(DefaultProgram) ? DefaultProgram : null;
    }

    private static string? ExistingData()
    {
        using var key = Registry.CurrentUser.OpenSubKey(FolderLocations.RegistryKey);
        if (key?.GetValue(FolderLocations.DataDirectoryValue) is string { Length: > 0 } configured &&
            TryNormalize(configured) is { } normalized &&
            Directory.Exists(normalized))
            return normalized;
        return FolderLocations.IsDataFolder(DefaultData) ? DefaultData : null;
    }

    private static string? TryNormalize(string path)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        try { return FolderLocations.Normalize(path); }
        catch (Exception error) when (error is ArgumentException or NotSupportedException or PathTooLongException)
        {
            return null;
        }
    }

    /// <summary>第一个可写、剩余空间够用的非系统固定磁盘；没有就用 %LOCALAPPDATA%。</summary>
    private static string SuggestedProgram()
    {
        var system = Path.GetPathRoot(Environment.GetFolderPath(Environment.SpecialFolder.Windows)) ?? "C:\\";
        foreach (var drive in DriveInfo.GetDrives().OrderBy(drive => drive.Name, StringComparer.OrdinalIgnoreCase))
        {
            try
            {
                if (drive.DriveType != DriveType.Fixed || !drive.IsReady) continue;
                if (string.Equals(drive.Name, system, StringComparison.OrdinalIgnoreCase)) continue;
                if (drive.AvailableFreeSpace < 2L * 1024 * 1024 * 1024) continue;
                var candidate = FolderLocations.Resolve(Path.Combine(drive.RootDirectory.FullName, FolderLocations.ProgramFolderName), FolderLocations.ProgramFolderName);
                if (FolderLocations.ProgramProblem(candidate, Path.Combine(drive.RootDirectory.FullName, FolderLocations.DataFolderName)) is null
                    && FolderLocations.CanWrite(candidate, out _))
                    return candidate;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                // 读不了的盘跳过。
            }
        }
        return DefaultProgram;
    }

    /// <summary>默认数据位置与程序同盘、并列存放：D:\PastePlus → D:\PastePlusData。</summary>
    private static string SuggestedData(string program)
    {
        if (FolderLocations.SamePath(program, DefaultProgram)) return DefaultData;
        var parent = Path.GetDirectoryName(program) ?? Path.GetPathRoot(program)!;
        return FolderLocations.Resolve(Path.Combine(parent, FolderLocations.DataFolderName), FolderLocations.DataFolderName);
    }

    private static string? ParentOf(string path)
    {
        var parent = Path.GetDirectoryName(path);
        while (parent is not null && !Directory.Exists(parent)) parent = Path.GetDirectoryName(parent);
        return parent;
    }

    private static string? Argument(string[] args, string name)
    {
        var index = Array.FindIndex(args, arg => string.Equals(arg, name, StringComparison.OrdinalIgnoreCase));
        return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
    }

    private static void Log(string message)
    {
        try { File.AppendAllText(LogPath, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {message}{Environment.NewLine}"); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    [LibraryImport("ole32.dll")]
    private static partial int CoInitializeEx(nint reserved, uint coInit);

    [LibraryImport("kernel32.dll")]
    private static partial ushort GetUserDefaultUILanguage();
}
