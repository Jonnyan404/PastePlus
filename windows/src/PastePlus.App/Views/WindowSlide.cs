using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Windows.Graphics;

namespace PastePlus.App.Views;

/// <summary>
/// 面板从屏幕边缘滑入、滑出：每帧移动窗口位置。曲线与 mac 版相同，cubic-bezier(0.32, 0.72, 0, 1)。
/// 新的动画会取代还没结束的上一个。
/// </summary>
internal sealed class WindowSlide : IDisposable
{
    private readonly AppWindow _window;
    private readonly UiTimer _timer;
    private readonly Stopwatch _clock = new();
    private readonly Windows.UI.ViewManagement.UISettings _uiSettings = new();
    private PointInt32 _from;
    private PointInt32 _to;
    private double _seconds;
    private Action? _completed;
    private bool _running;

    public WindowSlide(AppWindow window, DispatcherQueue queue)
    {
        _window = window;
        // 约 120 帧每秒的节奏推进；窗口移出屏幕时 XAML 不再渲染，不能依赖 CompositionTarget.Rendering。
        _timer = new UiTimer(queue, TimeSpan.FromMilliseconds(8), Step, repeating: true);
    }

    public void Run(PointInt32 from, PointInt32 to, TimeSpan duration, Action? completed = null)
    {
        Stop();
        _from = from;
        _to = to;
        _seconds = duration.TotalSeconds;
        _completed = completed;
        if (_seconds <= 0 || !_uiSettings.AnimationsEnabled)
        {
            _window.Move(to);
            _completed = null;
            completed?.Invoke();
            return;
        }
        _window.Move(from);
        _clock.Restart();
        _running = true;
        _timer.Start();
    }

    /// <summary>停在当前位置，不触发完成回调。</summary>
    public void Stop()
    {
        if (!_running) return;
        _running = false;
        _timer.Stop();
        _completed = null;
    }

    public void Dispose()
    {
        Stop();
        _timer.Dispose();
    }

    private void Step()
    {
        var t = _seconds <= 0 ? 1 : Math.Min(1, _clock.Elapsed.TotalSeconds / _seconds);
        var eased = Ease(t);
        _window.Move(new PointInt32(
            (int)Math.Round(_from.X + (_to.X - _from.X) * eased),
            (int)Math.Round(_from.Y + (_to.Y - _from.Y) * eased)));
        if (t < 1) return;
        var completed = _completed;
        Stop();
        completed?.Invoke();
    }

    /// <summary>cubic-bezier(0.32, 0.72, 0, 1)：先用牛顿迭代由时间求出曲线参数，再取纵坐标。</summary>
    private static double Ease(double t)
    {
        const double x1 = 0.32, y1 = 0.72, x2 = 0, y2 = 1;
        var s = t;
        for (var i = 0; i < 8; i++)
        {
            var slope = Derivative(s, x1, x2);
            if (Math.Abs(slope) < 1e-6) break;
            s = Math.Clamp(s - (Bezier(s, x1, x2) - t) / slope, 0, 1);
        }
        return Bezier(s, y1, y2);
    }

    private static double Bezier(double s, double a, double b) => 3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s;

    private static double Derivative(double s, double a, double b) => 3 * a * (1 - s) * (1 - s) + 6 * (b - a) * s * (1 - s) + 3 * (1 - b) * s * s;
}
