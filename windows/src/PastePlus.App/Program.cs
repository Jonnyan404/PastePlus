using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using PastePlus.App.Services;
using PastePlus.Native.Lifecycle;
using Velopack;

namespace PastePlus.App;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        // 必须放在最前面：安装、更新、卸载时 Velopack 会带特殊参数启动程序，在这里处理完就直接退出。
        VelopackApp.Build()
            .OnBeforeUninstallFastCallback(_ => Notifier.RemoveRegistration())
            .SetArgs(args)
            .Run();

        WaitForPreviousProcess(args);
        // --settings <分区>：打开设置的某一页（已在运行时交给正在运行的实例）。
        var settingsIndex = Array.IndexOf(args, "--settings");
        var command = settingsIndex >= 0 ? "settings:" + (settingsIndex + 1 < args.Length ? args[settingsIndex + 1] : "") : null;
        using var instance = SingleInstance.TryAcquire(command);
        if (instance is null) return 0; // 已经有一个 PastePlus 在运行，它会自己弹出面板

        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(callback =>
        {
            // 让 async/await 的后续代码回到 UI 线程执行。
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            // --updated：空闲时自动安装更新后由 Velopack 重新打开，和开机自启一样安静地回到托盘，再发通知说明已更新。
            var updated = args.Contains("--updated");
            _ = new App(instance, launchedAtLogin: args.Contains("--autostart") || updated || command is not null, updated, command);
        });
        return 0;
    }

    /// <summary>换数据位置时由旧进程启动，带 --wait-for 旧进程号：等它退出、释放数据库后再继续，最多等 15 秒。</summary>
    private static void WaitForPreviousProcess(string[] args)
    {
        var index = Array.IndexOf(args, "--wait-for");
        if (index < 0 || index + 1 >= args.Length || !int.TryParse(args[index + 1], out var id)) return;
        try
        {
            using var previous = System.Diagnostics.Process.GetProcessById(id);
            previous.WaitForExit(TimeSpan.FromSeconds(15));
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            // 旧进程已经退出或无法等待。
        }
    }
}
