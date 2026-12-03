using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;

namespace PastePlus.App.Views;

/// <summary>
/// 截图遮罩的宿主窗口：无边框、置顶、不进任务栏。每块屏幕一个，截完隐藏起来，下次截图直接拿来用。
/// </summary>
/// <remarks>
/// WinUI 每新建、关闭一个窗口都会留下约 1.5 MB 释放不掉的原生内存（CI 连续截图 12 次，每次涨约 1.7 MB），
/// 新建窗口本身也要几十毫秒。复用宿主后截图不再累积内存，呼出也更快；截图状态全部在 <see cref="ScreenshotWindow"/> 里，每次新建。
/// 长截图标注用的宿主不复用（<see cref="Reusable"/> 为 false），关闭时真正关掉。
/// </remarks>
internal sealed class CaptureHost : Window
{
    private bool _allowClose;
    private bool _inClosing;
    private bool _closeQueued;
    private bool _destroyed;
    private readonly Windows.Foundation.TypedEventHandler<AppWindow, AppWindowClosingEventArgs> _closing;

    public CaptureHost(bool reusable = true)
    {
        Reusable = reusable;
        Title = L("PastePlus 截图", "PastePlus Screenshot");
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsResizable = false;
        presenter.IsAlwaysOnTop = true;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        // Alt+F4 等关闭操作交给当前的截图会话处理（结束截图），宿主本身留着复用。
        _closing = (_, args) =>
        {
            if (_allowClose) return;
            args.Cancel = true;
            _inClosing = true;
            try
            {
                if (CloseRequested is { } requested) requested();
                else if (!Reusable) Destroy();
            }
            finally { _inClosing = false; }
        };
        AppWindow.Closing += _closing;
    }

    public bool Reusable { get; }

    /// <summary>上次盖住的屏幕（物理像素）和当时那块屏幕的 DPI：下次优先给同一块、缩放没变的屏幕用，
    /// 不让隐藏着的窗口换到缩放不同的屏幕上（界面缩放要等窗口处理完 DPI 变化才更新，冻结画面会按旧比例摆放）。</summary>
    public (int X, int Y, int Width, int Height, uint Dpi) Placement { get; set; }

    /// <summary>当前截图会话的“结束”处理；会话结束后清空。</summary>
    public Action? CloseRequested { get; set; }

    /// <summary>会话结束：隐藏并放掉内容；不复用的宿主直接关闭。</summary>
    public void Release()
    {
        CloseRequested = null;
        Content = null;
        if (Reusable)
        {
            AppWindow.Hide();
            return;
        }
        Destroy();
    }

    /// <summary>真正关闭窗口（程序退出，或不复用的宿主）。</summary>
    public void Destroy()
    {
        if (_destroyed) return;
        _allowClose = true;
        AppWindow.Closing -= _closing; // 原生窗口握着的回调退订掉，关掉的宿主才能被回收（见 WindowEvents）
        if (_inClosing)
        {
            if (!_closeQueued)
            {
                _closeQueued = true;
                if (!DispatcherQueue.TryEnqueue(CloseIfAlive)) CloseIfAlive();
            }
            return;
        }
        CloseIfAlive();
    }

    private void CloseIfAlive()
    {
        if (_destroyed) return;
        _destroyed = true;
        Close();
    }
}
