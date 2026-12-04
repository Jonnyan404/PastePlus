using Microsoft.UI.Dispatching;

namespace PastePlus.App.Views;

/// <summary>防抖：连续调用 <see cref="Restart"/> 时，只在最后一次调用后等待 delay 再执行一次。</summary>
/// <remarks>属于临时窗口时，窗口关闭要 <see cref="Dispose"/>（原因见 <see cref="UiTimer"/>）。</remarks>
internal sealed class Debouncer : IDisposable
{
    private readonly UiTimer _timer;

    public Debouncer(DispatcherQueue queue, TimeSpan delay, Action action) => _timer = new UiTimer(queue, delay, action);

    public void Restart() => _timer.Restart();

    public void Stop() => _timer.Stop();

    public void Dispose() => _timer.Dispose();
}
