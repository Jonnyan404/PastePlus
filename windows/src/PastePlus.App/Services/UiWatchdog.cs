using System.Diagnostics;
using Microsoft.UI.Dispatching;
using PastePlus.Core.Diagnostics;

namespace PastePlus.App.Services;

/// <summary>
/// 界面线程卡顿检测（诊断用，设置环境变量 PASTEPLUS_WATCHDOG=1 才开启，平时不占用任何唤醒）：
/// 后台线程每 250 ms 往界面线程投递一个空操作，超过 1 秒才执行就记一条日志，写明卡了多久。
/// </summary>
internal sealed class UiWatchdog : IDisposable
{
    private readonly DispatcherQueue _dispatcher;
    private readonly CancellationTokenSource _cancellation = new();
    private readonly ManualResetEventSlim _ping = new(false);
    private readonly ManualResetEventSlim _stopped = new(false);
    private readonly Thread _thread;
    private int _disposed;

    public UiWatchdog(DispatcherQueue dispatcher)
    {
        _dispatcher = dispatcher;
        _thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 卡顿检测", Priority = ThreadPriority.BelowNormal };
        _thread.Start();
        Log.Info("界面线程卡顿检测已开启");
    }

    private void Run()
    {
        var token = _cancellation.Token;
        try
        {
            while (!token.IsCancellationRequested)
            {
                _ping.Reset();
                var posted = Stopwatch.GetTimestamp();
                if (!_dispatcher.TryEnqueue(DispatcherQueuePriority.High, CompletePing)) return;
                if (!_ping.Wait(1000, token))
                {
                    _ping.Wait(token);
                    Log.Warn($"界面线程卡顿 {Stopwatch.GetElapsedTime(posted).TotalMilliseconds:F0} ms");
                }
                if (_stopped.Wait(250)) return;
            }
        }
        catch (OperationCanceledException)
        {
        }
        catch (ObjectDisposedException)
        {
        }
    }

    private void CompletePing()
    {
        if (Volatile.Read(ref _disposed) != 0) return;
        _ping.Set();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _stopped.Set();
        try { _cancellation.Cancel(); }
        catch (ObjectDisposedException) { }
        if (!_thread.IsAlive || _thread.Join(TimeSpan.FromMilliseconds(500))) _cancellation.Dispose();
        // 不 Dispose _ping / _stopped：两者不访问 WaitHandle 时无非托管句柄，且界面线程可能仍有已投递的 CompletePing。
    }
}
