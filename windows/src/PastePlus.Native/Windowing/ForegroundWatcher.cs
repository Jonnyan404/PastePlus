using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;

namespace PastePlus.Native.Windowing;

/// <summary>
/// 前台窗口切换的系统通知（SetWinEventHook：EVENT_SYSTEM_FOREGROUND、EVENT_SYSTEM_MINIMIZEEND）。
/// 代替定时轮询 GetForegroundWindow：空闲时界面线程不再每秒被唤醒几次，切换窗口时立刻收到通知。
/// </summary>
/// <remarks>
/// 只用 WINEVENT_OUTOFCONTEXT：不往其他进程注入代码，回调经由创建它的线程的消息循环投递，
/// 所以必须在界面线程上创建，<see cref="Changed"/> 也在界面线程上触发。
/// 跳过本进程的窗口（WINEVENT_SKIPOWNPROCESS）：需要的是“最近一个外部应用”。
/// </remarks>
public sealed unsafe partial class ForegroundWatcher : IDisposable
{
    private const uint EventSystemForeground = 0x0003;
    private const uint EventSystemMinimizeEnd = 0x0017;
    private const uint WinEventOutOfContext = 0x0000;
    private const uint WinEventSkipOwnProcess = 0x0002;

    private static ForegroundWatcher? _current;
    private nint _foregroundHook;
    private nint _restoreHook;

    public ForegroundWatcher()
    {
        _current = this;
        _foregroundHook = SetWinEventHook(EventSystemForeground, EventSystemForeground, 0, &OnWinEvent, 0, 0, WinEventOutOfContext | WinEventSkipOwnProcess);
        // 从最小化恢复的窗口有时不再单独发 FOREGROUND，补一个。
        _restoreHook = SetWinEventHook(EventSystemMinimizeEnd, EventSystemMinimizeEnd, 0, &OnWinEvent, 0, 0, WinEventOutOfContext | WinEventSkipOwnProcess);
        if (_foregroundHook == 0)
        {
            if (_restoreHook != 0)
            {
                UnhookWinEvent(_restoreHook);
                _restoreHook = 0;
            }
            if (ReferenceEquals(_current, this)) _current = null;
            Log.Warn("注册前台窗口通知失败，改为在需要时读取前台窗口");
        }
    }

    /// <summary>外部应用的窗口成为前台（在界面线程上触发）。</summary>
    public event EventHandler? Changed;

    /// <summary>注册成功时为 true；失败时调用方应在需要时直接读取前台窗口。</summary>
    public bool IsActive => _foregroundHook != 0;

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static void OnWinEvent(nint hook, uint eventType, nint window, int objectId, int childId, uint thread, uint time)
    {
        try
        {
            if (_current is { } watcher) watcher.Changed?.Invoke(watcher, EventArgs.Empty);
        }
        catch (Exception error)
        {
            // 异常不能穿过原生回调边界，否则进程会直接退出。
            Log.Error("处理前台窗口变化失败", error);
        }
    }

    public void Dispose()
    {
        if (_foregroundHook != 0)
        {
            UnhookWinEvent(_foregroundHook);
            _foregroundHook = 0;
        }
        if (_restoreHook != 0)
        {
            UnhookWinEvent(_restoreHook);
            _restoreHook = 0;
        }
        if (ReferenceEquals(_current, this)) _current = null;
    }

    [LibraryImport("user32.dll")]
    private static partial nint SetWinEventHook(uint eventMin, uint eventMax, nint module,
        delegate* unmanaged[Stdcall]<nint, uint, nint, int, int, uint, uint, void> callback, uint processId, uint threadId, uint flags);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool UnhookWinEvent(nint hook);
}
