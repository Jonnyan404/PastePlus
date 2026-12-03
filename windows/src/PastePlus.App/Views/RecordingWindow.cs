using Microsoft.UI;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Core.Recording;
using PastePlus.Native.Capture;
using PastePlus.Native.Recording;
using PastePlus.Native.Windowing;
using Windows.Foundation;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using static PastePlus.App.Views.PanelControls;
using Path = System.IO.Path;

namespace PastePlus.App.Views;

/// <summary>
/// 录屏浮条（mac RecordSessionHUDView）：截图遮罩关掉后，屏幕顶部居中显示进度、时间、停止和取消；
/// 录制区域外侧有一圈强调色细框（RegionFrame），倒计时时选区中间显示数字。三者都不会被录进视频。
/// 抓帧、编码、声音都在录屏引擎（<see cref="ScreenRecorder"/>）的专用线程上，这里只管界面：
/// MP4 边录边编码，停止后几乎立刻保存；导出失败保留录好的内容，可以重试。
/// </summary>
internal sealed class RecordingWindow : Window
{
    private static readonly Color HudFill = Color.FromArgb(245, 31, 33, 41); // mac 固定深色 rgb(0.12, 0.13, 0.16) @0.96
    private static readonly Color Recording = Color.FromArgb(255, 255, 69, 58);
    private static readonly Color Preparing = Color.FromArgb(255, 255, 159, 10);

    private readonly CaptureRegion _region;
    private readonly Palette _palette;
    private readonly SettingsService _settings;
    private readonly Action<string> _notice;
    private readonly RecordingPreferences _preferences;
    private readonly UiTimer _timer;
    private readonly PastePlus.App.Services.LiveObjects.Token _live = PastePlus.App.Services.LiveObjects.Track("录屏");
    private readonly CancellationTokenSource _cancellation = new();
    private readonly TextBlock _label;
    private readonly Ellipse _dot;
    private readonly Microsoft.UI.Xaml.Shapes.Path _ring;
    private readonly Grid _ringHost;
    private readonly Border _stop;
    private readonly TextBlock _stopText;
    private RegionFrame? _frame;
    private CountdownWindow? _countdown;
    private ScreenRecorder? _recorder;
    private ScreenRecording? _recording;
    private string _temporary = "";
    private double _maximumDuration;
    private bool _starting;
    private bool _stopping;
    private bool _exportFailed;
    private bool _closed;
    private bool _allowClose;

    /// <summary>正在准备、录制、导出，或录好了还没保存：退出和更新前要先处理。</summary>
    public bool HasUnsavedWork => _starting || _recorder is not null || _stopping || _recording is not null;

    public RecordingWindow(CaptureRegion region, Palette palette, SettingsService settings, Action<string> notice)
    {
        _region = region;
        _palette = palette;
        _settings = settings;
        _notice = notice;
        _preferences = settings.Current.Recording;
        Title = L("PastePlus 录屏", "PastePlus Recording");

        _dot = new Ellipse { Width = 16, Height = 16, Fill = Palette.Brush(Preparing), VerticalAlignment = VerticalAlignment.Center };
        _ring = new Microsoft.UI.Xaml.Shapes.Path { Stroke = Palette.Brush(Recording), StrokeThickness = 2.5, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
        _ringHost = new Grid { Width = 16, Height = 16, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
        _ringHost.Children.Add(new Ellipse { Stroke = Palette.Brush(Color.FromArgb(56, 255, 255, 255)), StrokeThickness = 2.5 });
        _ringHost.Children.Add(_ring);
        _ringHost.Children.Add(new Ellipse { Width = 5, Height = 5, Fill = Palette.Brush(Recording) });
        _label = Label(L("准备中…", "Preparing…"), 12, Color.FromArgb(255, 255, 255, 255), Microsoft.UI.Text.FontWeights.SemiBold);
        _label.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        _label.VerticalAlignment = VerticalAlignment.Center;
        _stopText = Label(L("停止", "Stop"), 11, palette.AccentForeground, Microsoft.UI.Text.FontWeights.SemiBold);
        _stop = new Border
        {
            Padding = new Thickness(10, 5, 10, 5), CornerRadius = new CornerRadius(12), Background = Palette.Brush(palette.Accent),
            Child = _stopText, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed,
        };
        ToolTipService.SetToolTip(_stop, L("提前结束并保存（空格）", "Finish & Save Early (Space)"));
        _stop.Tapped += async (_, args) =>
        {
            args.Handled = true;
            try { await StopOrRetryAsync(); }
            catch (Exception error) { Log.Error("停止录屏失败", error); }
        };
        var cancel = new Border { Padding = new Thickness(6), Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)), Child = Glyph("\uE711", 10, Color.FromArgb(217, 255, 255, 255)), VerticalAlignment = VerticalAlignment.Center };
        ToolTipService.SetToolTip(cancel, L("取消并丢弃（Esc）", "Cancel & Discard (Esc)"));
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(cancel, L("取消录屏", "Cancel Recording"));
        cancel.Tapped += (_, args) => { args.Handled = true; Discard(); };

        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
        row.Children.Add(_dot);
        row.Children.Add(_ringHost);
        row.Children.Add(_label);
        row.Children.Add(_stop);
        row.Children.Add(cancel);
        // mac 的浮条是胶囊：窗口透明，胶囊自己画（深色底、白 @0.14 描边）。
        var capsule = new Border
        {
            CornerRadius = new CornerRadius(23), Padding = new Thickness(14, 0, 10, 0), Background = Palette.Brush(HudFill),
            BorderBrush = Palette.Brush(Color.FromArgb(36, 255, 255, 255)), BorderThickness = new Thickness(1), Child = row,
        };
        var root = new Grid { Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)), RequestedTheme = ElementTheme.Dark, Children = { capsule } };
        root.KeyDown += async (_, args) =>
        {
            if (args.Key == VirtualKey.Escape) { args.Handled = true; Discard(); return; }
            if (args.Key != VirtualKey.Space) return;
            args.Handled = true;
            try { await StopOrRetryAsync(); }
            catch (Exception error) { Log.Error("停止录屏失败", error); }
        };
        Content = root;

        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsAlwaysOnTop = true;
        presenter.IsResizable = false;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        var hwnd = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
        FloatingWindow.Prepare(this);
        CaptureExclusion.Exclude(hwnd);
        var area = DisplayArea.GetFromPoint(new PointInt32(region.X + region.Width / 2, region.Y + region.Height / 2), DisplayAreaFallback.Nearest).WorkArea;
        AppWindow.Move(new PointInt32(area.X, area.Y)); // 先挪到目标屏幕再读缩放
        var scale = WindowHelper.ScaleFor(hwnd);
        var size = new SizeInt32((int)(380 * scale), (int)(46 * scale));
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - size.Width) / 2, area.Y + (int)(24 * scale), size.Width, size.Height));

        // 浮条上的时间和进度环 10 次 / 秒刷新就够了；抓帧不在界面线程上，不受它影响。
        _timer = new UiTimer(DispatcherQueue, TimeSpan.FromMilliseconds(100), () => UpdateProgress(), repeating: true);
        Windows.Foundation.TypedEventHandler<Microsoft.UI.Windowing.AppWindow, Microsoft.UI.Windowing.AppWindowClosingEventArgs> closing = (_, args) =>
        {
            if (_allowClose || !HasUnsavedWork) return;
            args.Cancel = true;
            // 不能在 AppWindow.Closing 回调里同步调用 Close()（会触发 WinUI 重入异常），延后到下一轮消息循环关闭。
            DispatcherQueue.TryEnqueue(Discard);
        };
        AppWindow.Closing += closing;
        this.WhenClosed(() =>
        {
            _closed = true;
            _cancellation.Cancel();
            // 原生对象握着的回调都退订，关掉的浮条才能被回收（见 UiTimer、WindowEvents）。
            _timer.Dispose();
            AppWindow.Closing -= closing;
            _recorder?.Cancel();
            _recorder = null;
            _recording = null;
            _frame?.Dispose();
            _frame = null;
            _countdown?.Close();
            _countdown = null;
            DeleteTemporaryDirectory();
            _cancellation.Dispose();
        });
    }

    /// <summary>显示浮条和选区框，倒计时后开始录制。</summary>
    public async Task StartAsync()
    {
        if (_closed) return;
        _starting = true;
        try
        {
            var token = _cancellation.Token;
            AppWindow.Show(activateWindow: false); // 不抢焦点：用户要录的是别的应用
            FloatingWindow.ClipToClient(this);
            var hwnd = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
            try
            {
                var accent = _palette.Accent;
                _frame = new RegionFrame(_region.X, _region.Y, _region.Width, _region.Height, (uint)(accent.R << 16 | accent.G << 8 | accent.B), WindowHelper.ScaleFor(hwnd));
            }
            catch (Exception error) { Log.Error("显示录制区域边框失败", error); }
            _maximumDuration = Math.Clamp(_preferences.Duration, 1, 1800);
            _temporary = Path.Combine(Path.GetTempPath(), "PastePlus-recording-" + Guid.NewGuid().ToString("N"));
            if (_preferences.Countdown)
            {
                _countdown = new CountdownWindow(_region);
                for (var count = 3; count > 0; count--)
                {
                    if (_closed || token.IsCancellationRequested) return;
                    _label.Text = L($"准备中 · {count}", $"Preparing · {count}");
                    _countdown.Show(count);
                    await Task.Delay(1000, token);
                }
                _countdown.Close();
                _countdown = null;
            }
            if (_closed || token.IsCancellationRequested) return;
            var accentColor = _palette.Accent;
            var options = new ScreenRecorderOptions
            {
                Region = _region,
                DisplayScale = WindowHelper.ScaleFor(hwnd),
                Fps = _preferences.Fps,
                Gif = _preferences.Gif,
                HighQuality = _preferences.HighQuality,
                Cursor = _preferences.Cursor,
                Clicks = _preferences.Clicks,
                Keys = _preferences.Keys,
                SystemAudio = !_preferences.Gif && _preferences.SystemAudio,
                Microphone = !_preferences.Gif && _preferences.Microphone,
                AutoZoom = !_preferences.Gif && _preferences.AutoZoom,
                Intensity = (RecordingZoomIntensity)Math.Clamp(_preferences.Intensity, 0, 2),
                Sensitivity = (RecordingZoomSensitivity)Math.Clamp(_preferences.Sensitivity, 0, 2),
                MaxDuration = _maximumDuration,
                TemporaryDirectory = _temporary,
                Accent = (uint)(accentColor.R << 16 | accentColor.G << 8 | accentColor.B),
            };
            var recorder = await ScreenRecorder.StartAsync(options);
            if (_closed || token.IsCancellationRequested) { recorder.Cancel(); return; }
            _recorder = recorder;
            _dot.Visibility = Visibility.Collapsed;
            _ringHost.Visibility = Visibility.Visible;
            _stop.Visibility = Visibility.Visible;
            _timer.Start();
            UpdateProgress();
            foreach (var warning in recorder.Warnings) _notice(warning);
            // 录到最长时长自动停下：回到界面线程保存。
            _ = recorder.Completion.ContinueWith(_ => DispatcherQueue.TryEnqueue(async () =>
            {
                try { await StopAsync(); }
                catch (Exception error) { Log.Error("自动停止录屏失败", error); }
            }), TaskScheduler.Default);
        }
        catch (OperationCanceledException) { }
        catch (Exception error)
        {
            Log.Error("启动录屏失败", error);
            if (!_closed)
            {
                _notice(L("无法开始录屏：", "Could not start recording: ") + error.Message);
                Discard();
            }
        }
        finally { _starting = false; }
    }

    private async Task StopOrRetryAsync()
    {
        if (_exportFailed) { _exportFailed = false; await ExportAsync(); }
        else await StopAsync();
    }

    private async Task StopAsync()
    {
        if (_closed || _stopping || _recorder is not { } recorder) return;
        _stopping = true;
        try
        {
            _timer.Stop();
            _stop.Visibility = Visibility.Collapsed;
            _label.Text = L("正在收尾…", "Finishing…");
            _frame?.Dispose();
            _frame = null;
            _recording = await recorder.StopAsync();
            _recorder = null;
            recorder.Dispose();
        }
        catch (Exception error)
        {
            Log.Error("录屏失败", error);
            _recorder = null;
            _stopping = false;
            if (!_closed)
            {
                _notice(L("录屏中断：", "Recording interrupted: ") + error.Message);
                Discard();
            }
            return;
        }
        _stopping = false;
        if (_closed) { _recording = null; return; }
        if (_recording.FrameCount == 0) { _notice(L("没有录到画面", "No frames captured")); Discard(); return; }
        await ExportAsync();
    }

    private async Task ExportAsync()
    {
        if (_closed || _stopping || _recording is not { } recording) return;
        _stopping = true;
        try
        {
            var token = _cancellation.Token;
            _stop.Visibility = Visibility.Collapsed;
            _ringHost.Visibility = Visibility.Collapsed;
            _dot.Visibility = Visibility.Visible;
            _dot.Fill = Palette.Brush(_palette.Accent);
            _label.Text = L("正在保存…", "Saving…");
            var extension = recording.Options.Gif ? "gif" : "mp4";
            string destination;
            if (_preferences.AskOutputPath)
            {
                if (SaveFileDialog.Choose(Win32Interop.GetWindowFromWindowId(AppWindow.Id), extension, L("保存录屏", "Save Recording")) is not { } chosen)
                {
                    ShowRetry(L("未保存 · 点“保存”重新选择位置", "Not saved · Click Save to choose a location"));
                    return;
                }
                destination = chosen;
            }
            else
            {
                var directory = _preferences.Directory.Length > 0 ? _preferences.Directory : DefaultDownloadsDirectory();
                Directory.CreateDirectory(directory);
                destination = Path.Combine(Path.GetFullPath(directory), $"PastePlus-{DateTime.Now:yyyyMMdd-HHmmss}.{extension}");
                if (File.Exists(destination)) destination = Path.Combine(Path.GetFullPath(directory), $"PastePlus-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.{extension}");
            }
            var progress = new Progress<double>(value => { if (!_closed && !_exportFailed) _label.Text = L($"正在保存 {value:P0}", $"Saving {value:P0}"); });
            await RecordingExporter.ExportAsync(recording, destination, progress, token);
            _recording = null;
            DeleteTemporaryDirectory();
            if (_closed) return;
            _notice(L("录屏已保存：", "Recording saved: ") + destination);
            _allowClose = true;
            Close();
        }
        catch (OperationCanceledException) { }
        catch (Exception error)
        {
            Log.Error("导出录屏失败", error);
            ShowRetry(L("保存失败，可重试", "Save failed. Try again"));
        }
        finally { _stopping = false; }
    }

    private void ShowRetry(string message)
    {
        if (_closed) return;
        _exportFailed = true;
        _label.Text = message;
        _stopText.Text = _preferences.AskOutputPath ? L("保存", "Save") : L("重试", "Retry");
        _stop.Visibility = Visibility.Visible;
        _ringHost.Visibility = Visibility.Collapsed;
        _dot.Visibility = Visibility.Visible;
        _dot.Fill = Palette.Brush(Preparing);
    }

    /// <summary>取消（mac cancelRecording(discard: true)）：停掉一切、删除临时文件、关闭浮条和选区框。</summary>
    private void Discard()
    {
        if (_closed || _allowClose) return;
        _cancellation.Cancel();
        _timer.Stop();
        _recorder?.Cancel();
        _recorder = null;
        _recording = null;
        DeleteTemporaryDirectory();
        _allowClose = true;
        Close();
    }

    private void DeleteTemporaryDirectory()
    {
        if (_temporary.Length == 0) return;
        try
        {
            if (Directory.Exists(_temporary)) Directory.Delete(_temporary, recursive: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Log.Error("清理录屏临时文件失败", error);
        }
    }

    private static string DefaultDownloadsDirectory()
    {
        try
        {
            var downloads = Windows.Storage.UserDataPaths.GetDefault().Downloads;
            if (!string.IsNullOrWhiteSpace(downloads)) return downloads;
        }
        catch (Exception error)
        {
            Log.Warn($"读取系统下载目录失败，改用默认路径：{error.Message}");
        }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    /// <summary>进度环和“已录 / 上限”时间（mac formatClock：一分钟内写 3s，之后写 1:05）。</summary>
    private void UpdateProgress()
    {
        if (_recorder is not { } recorder || _stopping) return;
        var elapsed = recorder.Elapsed;
        _label.Text = $"{RecordingQuality.Clock(elapsed)} / {RecordingQuality.Clock(_maximumDuration)}";
        var fraction = Math.Clamp(elapsed / _maximumDuration, 0, 0.9999);
        var angle = fraction * 2 * Math.PI;
        const double radius = 6.75, center = 8;
        var figure = new PathFigure { StartPoint = new Point(center, center - radius), IsClosed = false };
        figure.Segments.Add(new ArcSegment
        {
            Point = new Point(center + radius * Math.Sin(angle), center - radius * Math.Cos(angle)),
            Size = new Size(radius, radius), SweepDirection = SweepDirection.Clockwise, IsLargeArc = fraction > 0.5,
        });
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        _ring.Data = geometry;
    }
}

/// <summary>倒计时数字（mac RecordCountdownView）：选区中央一块深色圆角方块，鼠标点击穿透，不会被录进去。</summary>
internal sealed class CountdownWindow : Window
{
    private readonly TextBlock _digit;

    public CountdownWindow(CaptureRegion region)
    {
        _digit = new TextBlock
        {
            FontSize = 64, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = Palette.Brush(Color.FromArgb(255, 255, 255, 255)),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        // mac 是直接画在桌面上的白色大字；Windows 上给数字垫一块半透明圆角底，任何背景上都看得清。
        Content = new Grid
        {
            Background = Palette.Brush(Color.FromArgb(0, 0, 0, 0)),
            Children = { new Border { CornerRadius = new CornerRadius(28), Background = Palette.Brush(Color.FromArgb(150, 0, 0, 0)), Child = _digit } },
        };
        var presenter = OverlappedPresenter.Create();
        presenter.SetBorderAndTitleBar(false, false);
        presenter.IsAlwaysOnTop = true;
        presenter.IsResizable = false;
        AppWindow.SetPresenter(presenter);
        AppWindow.IsShownInSwitchers = false;
        var hwnd = Win32Interop.GetWindowFromWindowId(AppWindow.Id);
        FloatingWindow.Prepare(this);
        CaptureExclusion.Exclude(hwnd);
        TransparentWindow.SetMouseTransparent(hwnd, true);
        AppWindow.Move(new PointInt32(region.X + region.Width / 2, region.Y + region.Height / 2));
        var side = (int)(120 * WindowHelper.ScaleFor(hwnd));
        AppWindow.MoveAndResize(new RectInt32(region.X + (region.Width - side) / 2, region.Y + (region.Height - side) / 2, side, side));
    }

    public void Show(int value)
    {
        _digit.Text = value.ToString(System.Globalization.CultureInfo.InvariantCulture);
        if (!AppWindow.IsVisible)
        {
            AppWindow.Show(activateWindow: false);
            FloatingWindow.ClipToClient(this);
        }
    }
}
