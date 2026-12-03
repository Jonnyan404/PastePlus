using Microsoft.UI.Dispatching;
using Windows.Foundation;

namespace PastePlus.App.Views;

/// <summary>
/// 界面线程计时器。临时窗口（截图、钉图、录屏浮条、拼图、待办）关闭时必须 <see cref="Dispose"/>，退订 Tick。
/// </summary>
/// <remarks>
/// 原生的 DispatcherQueueTimer 握着 Tick 回调，回调引用窗口，窗口又引用着计时器。这个环跨过了原生边界，
/// 计时器又不像 XAML 元素那样参与引用跟踪，垃圾回收认不出它是垃圾：只停不退订的话，关掉的窗口连同里面的
/// 界面元素、图片会一直留在内存里，每截一次图、每关一张钉图都留下一份（CI 连续截图每次约 +1.3 MB）。
/// </remarks>
internal sealed class UiTimer : IDisposable
{
    private readonly TypedEventHandler<DispatcherQueueTimer, object> _tick;
    private DispatcherQueueTimer? _timer;

    public UiTimer(DispatcherQueue queue, TimeSpan interval, Action tick, bool repeating = false)
    {
        _tick = (_, _) => tick();
        _timer = queue.CreateTimer();
        _timer.Interval = interval;
        _timer.IsRepeating = repeating;
        _timer.Tick += _tick;
    }

    public TimeSpan Interval
    {
        get => _timer?.Interval ?? TimeSpan.Zero;
        set { if (_timer is not null) _timer.Interval = value; }
    }

    public bool IsRunning => _timer?.IsRunning == true;

    public void Start() => _timer?.Start();

    public void Stop() => _timer?.Stop();

    /// <summary>从头重新计时（防抖）。</summary>
    public void Restart()
    {
        if (_timer is null) return;
        _timer.Stop();
        _timer.Start();
    }

    /// <summary>停下并退订；之后的 Start / Stop 都不再生效。可以重复调用。</summary>
    public void Dispose()
    {
        if (_timer is not { } timer) return;
        _timer = null;
        timer.Stop();
        timer.Tick -= _tick;
    }
}
