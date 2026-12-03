using System.Diagnostics;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using PastePlus.Core.Recording;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.System.Com;

namespace PastePlus.Native.Recording;

/// <summary>一次区域录屏的参数（对应 mac ScreenRecordSettings 在录制时用到的部分）。</summary>
public sealed record ScreenRecorderOptions
{
    /// <summary>录制区域，虚拟桌面的物理像素坐标。</summary>
    public required CaptureRegion Region { get; init; }
    /// <summary>区域所在屏幕的缩放比例（150% 为 1.5）：叠加层按逻辑像素计算大小。</summary>
    public double DisplayScale { get; init; } = 1;
    public int Fps { get; init; } = 15;
    public bool Gif { get; init; }
    public bool HighQuality { get; init; } = true;
    public bool Cursor { get; init; } = true;
    public bool Clicks { get; init; } = true;
    public bool Keys { get; init; } = true;
    public bool SystemAudio { get; init; }
    public bool Microphone { get; init; }
    public bool AutoZoom { get; init; }
    public RecordingZoomIntensity Intensity { get; init; } = RecordingZoomIntensity.Standard;
    public RecordingZoomSensitivity Sensitivity { get; init; } = RecordingZoomSensitivity.Standard;
    public double MaxDuration { get; init; } = 5;
    /// <summary>这次录制的临时文件夹（录完导出成功后删除）。</summary>
    public required string TemporaryDirectory { get; init; }
    /// <summary>点击波纹的强调色 0xRRGGBB。</summary>
    public uint Accent { get; init; } = 0x5B6CFF;
    /// <summary>为 false 时只用 GDI 抓帧（测试和排查用）。</summary>
    public bool UseDesktopDuplication { get; init; } = true;
}

/// <summary>录完、还没导出的一段录屏。</summary>
public sealed record ScreenRecording(
    ScreenRecorderOptions Options,
    string? VideoPath,
    GifFrameSpool? GifFrames,
    int Width,
    int Height,
    int OutputWidth,
    int OutputHeight,
    double Duration,
    int FrameCount,
    RecordingTelemetry Telemetry,
    IReadOnlyList<RecordingClickPulse> Pulses,
    IReadOnlyList<RecordingKeyChip> KeyChips,
    bool OverlaysPending);

/// <summary>
/// 区域录屏引擎：专用线程按目标帧率抓帧（DXGI 桌面复制 / GDI），MP4 边录边用 Media Foundation 编码，
/// GIF 先把帧压缩存进临时文件夹；系统声音和麦克风混成一条音轨；点击、按键实时画进画面
/// （开了自动运镜时留到导出时随镜头一起画）。内存占用与录制时长无关。
/// </summary>
public sealed class ScreenRecorder : IDisposable
{
    private readonly ScreenRecorderOptions _options;
    private readonly Stopwatch _clock = new();
    private readonly Thread _thread;
    private readonly TaskCompletionSource _started = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly TaskCompletionSource<ScreenRecording> _result = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly RecordingOverlayState _overlays = new();
    private readonly List<string> _warnings = [];
    private readonly ManualResetEvent _stopSignal = new(false);
    private volatile bool _stop;
    private volatile bool _cancelled;
    private long _audioOrigin;

    /// <summary>声音时间轴的零点；录制真正开始之前为 null。</summary>
    private long? AudioOrigin() => Interlocked.Read(ref _audioOrigin) is var origin and not 0 ? origin : null;
    private Exception? _startFailure;
    private int _frames;

    private ScreenRecorder(ScreenRecorderOptions options)
    {
        _options = options;
        _thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 录屏", Priority = ThreadPriority.AboveNormal };
    }

    /// <summary>
    /// 开始录制，等到第一帧写出才完成；准备阶段（创建显卡设备、编码器，打开声音设备）都在录屏线程上做，不占界面线程。
    /// 准备失败（没有编码器、磁盘不可写等）直接抛出。
    /// </summary>
    public static async Task<ScreenRecorder> StartAsync(ScreenRecorderOptions options)
    {
        Directory.CreateDirectory(options.TemporaryDirectory);
        var recorder = new ScreenRecorder(options);
        recorder._thread.Start();
        await recorder._started.Task.ConfigureAwait(false);
        if (recorder._startFailure is { } failure)
        {
            recorder.Dispose();
            throw new InvalidOperationException(failure.Message, failure);
        }
        return recorder;
    }

    /// <summary>已经录了多少秒。</summary>
    public double Elapsed => Math.Min(_clock.Elapsed.TotalSeconds, _options.MaxDuration);

    public int FrameCount => Volatile.Read(ref _frames);

    /// <summary>录制过程中要告诉用户的事（例如没有麦克风）。</summary>
    public IReadOnlyList<string> Warnings { get { lock (_warnings) return [.. _warnings]; } }

    /// <summary>录到最长时长或出错自动停下时完成；<see cref="StopAsync"/> 也返回同一个结果。</summary>
    public Task<ScreenRecording> Completion => _result.Task;

    /// <summary>提前结束（空格、停止按钮），等编码器收尾后返回录好的内容。</summary>
    public Task<ScreenRecording> StopAsync()
    {
        SignalStop();
        return _result.Task;
    }

    /// <summary>放弃这段录制：停下并删除临时文件。</summary>
    public void Cancel()
    {
        _cancelled = true;
        SignalStop();
        if (_thread.IsAlive) _thread.Join(TimeSpan.FromSeconds(3));
        try { if (Directory.Exists(_options.TemporaryDirectory)) Directory.Delete(_options.TemporaryDirectory, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Error("清理录屏临时文件失败", error); }
    }

    private void SignalStop()
    {
        _stop = true;
        try { _stopSignal.Set(); } catch (ObjectDisposedException) { }
    }

    private void Warn(string message)
    {
        lock (_warnings) _warnings.Add(message);
    }

    /// <summary>
    /// 输出尺寸：GIF 最长边 800；MP4 按画质 1920 / 3840。开了自动运镜时先按原始像素录（不超过 3840），
    /// 推近后的画面才清楚，导出时再缩到最终尺寸（mac 同样做法）。
    /// </summary>
    public static (int CaptureWidth, int CaptureHeight, int FinalWidth, int FinalHeight) Sizes(ScreenRecorderOptions options)
    {
        var region = options.Region;
        if (options.Gif)
        {
            var gif = RecordingQuality.Fit(region.Width, region.Height, RecordingQuality.GifMaxEdge);
            return (gif.Width, gif.Height, gif.Width, gif.Height);
        }
        var final = RecordingQuality.Fit(region.Width, region.Height, RecordingQuality.Mp4MaxEdge(options.HighQuality));
        if (!options.AutoZoom) return (final.Width, final.Height, final.Width, final.Height);
        var source = RecordingQuality.Fit(region.Width, region.Height, RecordingQuality.Mp4MaxEdge(highQuality: true));
        return (source.Width, source.Height, final.Width, final.Height);
    }

    private unsafe void Run()
    {
        PInvoke.CoInitializeEx(null, COINIT.COINIT_MULTITHREADED);
        var options = _options;
        var region = options.Region;
        var (width, height, finalWidth, finalHeight) = Sizes(options);
        var fps = options.Gif ? Math.Min(RecordingQuality.ClampFps(options.Fps), RecordingQuality.GifMaxFps) : RecordingQuality.ClampFps(options.Fps);
        var pointsWidth = region.Width / Math.Max(options.DisplayScale, 0.5);
        var pointsHeight = region.Height / Math.Max(options.DisplayScale, 0.5);
        ScreenGrabber? grabber = null;
        MediaWriter? writer = null;
        AudioMixer? mixer = null;
        var audio = new List<AudioCapture>();
        InputMonitor? input = null;
        OverlayRenderer? overlays = null;
        GifFrameSpool? gifFrames = null;
        var cursor = new List<RecordingCursorSample>();
        string? videoPath = null;
        var bitrate = 0;
        var timer = HighResolutionTimer.Create();
        var lastTime = 0.0;
        try
        {
            grabber = new ScreenGrabber(region.X, region.Y, region.Width, region.Height, width, height, options.UseDesktopDuplication);
            if (options.Gif) gifFrames = GifFrameSpool.Create(Path.Combine(options.TemporaryDirectory, "frames.bin"), width * height * 4);
            overlays = new OverlayRenderer(options.Accent);
            if (!options.Gif)
            {
                var sources = new List<AudioSourceKind>();
                if (options.SystemAudio) sources.Add(AudioSourceKind.System);
                if (options.Microphone) sources.Add(AudioSourceKind.Microphone);
                if (sources.Count > 0)
                {
                    mixer = new AudioMixer(sources.Count);
                    for (var index = 0; index < sources.Count; index++)
                    {
                        if (AudioCapture.Start(sources[index], mixer, index, AudioOrigin, out var failure) is { } capture) audio.Add(capture);
                        else if (failure is not null) Warn(failure);
                    }
                    if (audio.Count == 0) mixer = null;
                }
                videoPath = Path.Combine(options.TemporaryDirectory, "capture.mp4");
                // 自动运镜的临时文件还要再编码一次，用高画质码率，避免两次压缩糊掉。
                bitrate = RecordingQuality.AverageBitrate(options.HighQuality || options.AutoZoom, width, height, fps);
                writer = MediaWriter.Create(videoPath, width, height, fps, bitrate, audio: mixer is not null);
            }
            if (options.Clicks || options.Keys || options.AutoZoom)
            {
                input = new InputMonitor(region, options.DisplayScale, () => _clock.Elapsed.TotalSeconds, options.Clicks, options.Keys, _overlays);
            }
            Log.Info($"开始录屏：{(options.Gif ? "GIF" : "MP4")} {width}x{height}@{fps}，{grabber.Method}，声音 {audio.Count} 路，自动运镜 {options.AutoZoom}");
        }
        catch (Exception error)
        {
            Log.Error("准备录屏失败", error);
            _startFailure = error;
            Cleanup();
            _started.TrySetResult();
            return;
        }

        var interval = 1.0 / fps;
        var pcm = new short[AudioMixer.SampleRate * AudioMixer.Channels];
        var mixed = new float[AudioMixer.SampleRate * AudioMixer.Channels];
        var slowFrames = 0;
        var frameIndex = 0L;
        // 视频时钟和声音的零点在同一刻取：之前打开设备、编码器花的时间不会让声音比画面提前。
        Interlocked.Exchange(ref _audioOrigin, AudioCapture.Now100ns());
        _clock.Start();
        try
        {
            while (!_stop)
            {
                var due = frameIndex * interval;
                if (due >= options.MaxDuration) break;
                timer.WaitUntil(_clock, due, _stopSignal, () => _stop);
                if (_stop) break;
                var time = _clock.Elapsed.TotalSeconds;
                if (time >= options.MaxDuration) break;
                var began = _clock.Elapsed.TotalSeconds;

                grabber.Capture(options.Cursor);
                var (cursorX, cursorY) = Windowing.WindowHelper.CursorPosition();
                if (cursor.Count < 200_000) cursor.Add(new(time, (cursorX - region.X) / (double)region.Width, (cursorY - region.Y) / (double)region.Height));
                if (!options.AutoZoom)
                {
                    var (pulses, keys) = _overlays.Snapshot(time);
                    overlays.Draw(grabber.OutputSurface, pointsWidth, pointsHeight, pulses, keys);
                }
                if (writer is not null)
                {
                    try
                    {
                        writer.WriteVideo(grabber.Output, (long)Math.Round(time * 1e7), (long)Math.Round(interval * 1e7));
                    }
                    catch (Exception error) when (_frames == 0 && videoPath is not null)
                    {
                        // 个别显卡编码器创建成功、第一帧才报错：改用系统软件编码器重来一次。
                        Log.Warn($"显卡编码第一帧失败，改用软件编码：{error.Message}");
                        writer.Dispose();
                        try { File.Delete(videoPath); } catch (IOException) { }
                        writer = MediaWriter.Create(videoPath, width, height, fps, bitrate, audio: mixer is not null, allowHardware: false);
                        writer.WriteVideo(grabber.Output, (long)Math.Round(time * 1e7), (long)Math.Round(interval * 1e7));
                    }
                    if (mixer is not null) DrainAudio(writer, mixer, (long)(_clock.Elapsed.TotalSeconds * AudioMixer.SampleRate), mixed, pcm, flush: false);
                }
                else
                {
                    gifFrames!.Append(grabber.Output, time);
                }
                lastTime = time;
                Interlocked.Increment(ref _frames);
                if (_frames == 1) _started.TrySetResult();

                // 跟不上目标帧率时跳过已经过时的帧，时间戳始终是真实采集时刻，画面和声音不会越录越偏。
                var spent = _clock.Elapsed.TotalSeconds - began;
                if (spent > interval * 1.5 && ++slowFrames % 60 == 1) Log.Info($"录屏单帧耗时 {spent * 1000:F0} ms（目标 {interval * 1000:F0} ms）");
                frameIndex = Math.Max(frameIndex + 1, (long)Math.Floor(_clock.Elapsed.TotalSeconds / interval) + 1);
            }
            _clock.Stop();
            var duration = Math.Min(Math.Max(lastTime + interval, _clock.Elapsed.TotalSeconds), options.MaxDuration);
            foreach (var capture in audio) capture.Dispose();
            audio.Clear();
            if (!_cancelled && writer is not null)
            {
                if (mixer is not null) DrainAudio(writer, mixer, (long)Math.Round(duration * AudioMixer.SampleRate), mixed, pcm, flush: true);
                writer.Finish();
            }
            if (_cancelled)
            {
                Cleanup();
                _result.TrySetCanceled();
                return;
            }
            var events = input?.Events() ?? [];
            var (pulseHistory, keyHistory) = _overlays.History();
            var telemetry = new RecordingTelemetry(cursor, events, duration, pointsWidth, pointsHeight);
            Log.Info($"录屏结束：{_frames} 帧，{duration:F1} 秒（平均 {_frames / Math.Max(duration, 0.001):F1} fps），点击 {pulseHistory.Count}，按键 {keyHistory.Count}");
            Cleanup();
            _result.TrySetResult(new ScreenRecording(options, videoPath, gifFrames, width, height, finalWidth, finalHeight, duration, _frames,
                telemetry, pulseHistory, keyHistory, OverlaysPending: options.AutoZoom && !options.Gif));
        }
        catch (Exception error)
        {
            Log.Error("录屏中断", error);
            if (_frames == 0) _startFailure ??= error;
            Cleanup();
            _result.TrySetException(error);
        }
        finally
        {
            _started.TrySetResult();
            timer.Dispose();
            PInvoke.CoUninitialize();
        }

        void Cleanup()
        {
            gifFrames?.Complete(); // 关闭临时帧文件：导出要读，放弃时临时文件夹也要能删
            foreach (var capture in audio) capture.Dispose();
            audio.Clear();
            input?.Dispose();
            input = null;
            writer?.Dispose();
            writer = null;
            overlays?.Dispose();
            overlays = null;
            grabber?.Dispose();
            grabber = null;
        }
    }

    /// <summary>把混好的声音（float）转成 16 位 PCM 写进 MP4。</summary>
    private static void DrainAudio(MediaWriter writer, AudioMixer mixer, long nowFrame, float[] mixed, short[] pcm, bool flush)
    {
        while (true)
        {
            var start = mixer.WrittenFrames;
            var frames = mixer.Read(nowFrame, mixed, flush);
            if (frames == 0) return;
            var count = frames * AudioMixer.Channels;
            for (var index = 0; index < count; index++) pcm[index] = (short)Math.Clamp(Math.Round(mixed[index] * 32767), -32768, 32767);
            writer.WriteAudio(pcm.AsSpan(0, count), start * 10_000_000 / AudioMixer.SampleRate, (long)frames * 10_000_000 / AudioMixer.SampleRate);
        }
    }

    public void Dispose()
    {
        SignalStop();
        if (_thread.IsAlive && Thread.CurrentThread != _thread) _thread.Join(TimeSpan.FromSeconds(5));
        if (!_thread.IsAlive) _stopSignal.Dispose();
    }
}

/// <summary>
/// 高精度等待：Windows 10 1803 起支持高精度可等待计时器（不必调整全系统的计时器精度）；
/// 不支持时退回可中断等待，并在最后极短时间内微调，保证帧间隔均匀。
/// </summary>
internal sealed unsafe class HighResolutionTimer : IDisposable
{
    private const uint HighResolution = 0x00000002; // CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
    private const uint AllAccess = 0x1F0003;         // TIMER_ALL_ACCESS
    private HANDLE _timer;

    public static HighResolutionTimer Create()
    {
        var timer = new HighResolutionTimer();
        timer._timer = PInvoke.CreateWaitableTimerEx((Windows.Win32.Security.SECURITY_ATTRIBUTES*)null, default(PCWSTR), HighResolution, AllAccess);
        return timer;
    }

    public void WaitUntil(Stopwatch clock, double seconds, WaitHandle? stopHandle = null, Func<bool>? shouldStop = null)
    {
        while (shouldStop is null || !shouldStop())
        {
            var remaining = seconds - clock.Elapsed.TotalSeconds;
            if (remaining <= 0) return;

            if (!_timer.IsNull && remaining > 0.0005)
            {
                // 高精度计时器分辨率约 0.5 ms：留 0.25 ms 余量，使用 INFINITE 等待支持任意时长并避免空转。
                var due = -(long)(Math.Max(0.0002, remaining - 0.00025) * 1e7);
                if (PInvoke.SetWaitableTimer(_timer, &due, 0, null, null, false))
                {
                    WaitTimerOrStop(stopHandle);
                    continue;
                }
            }

            if (remaining > 0.003)
            {
                var ms = (int)Math.Min((remaining - 0.002) * 1000, int.MaxValue);
                if (stopHandle is not null) stopHandle.WaitOne(ms);
                else Thread.Sleep(ms);
                continue;
            }

            while ((shouldStop is null || !shouldStop()) && clock.Elapsed.TotalSeconds < seconds) Thread.SpinWait(32);
            return;
        }
    }

    private void WaitTimerOrStop(WaitHandle? stopHandle)
    {
        if (stopHandle is null)
        {
            PInvoke.WaitForSingleObject(_timer, PInvoke.INFINITE);
            return;
        }
        var safeHandle = stopHandle.SafeWaitHandle;
        var addedRef = false;
        try
        {
            safeHandle.DangerousAddRef(ref addedRef);
            var handles = stackalloc HANDLE[2];
            handles[0] = _timer;
            handles[1] = (HANDLE)safeHandle.DangerousGetHandle();
            PInvoke.WaitForMultipleObjects(2, handles, false, PInvoke.INFINITE);
        }
        catch (ObjectDisposedException)
        {
        }
        finally
        {
            if (addedRef) safeHandle.DangerousRelease();
        }
    }

    public void Dispose()
    {
        if (!_timer.IsNull) PInvoke.CloseHandle(_timer);
        _timer = default;
    }
}
