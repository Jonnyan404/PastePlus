using PastePlus.Core.Diagnostics;
using PastePlus.Core.Recording;
using Windows.Win32;
using Windows.Win32.Media.MediaFoundation;
using Windows.Win32.System.Com;

namespace PastePlus.Native.Recording;

/// <summary>
/// 把录好的内容导出成最终文件：MP4 没开自动运镜时直接搬走临时文件（录制时已编码好，瞬间完成）；
/// 开了自动运镜按镜头轨迹重新渲染（叠加层随镜头画，音轨原样沿用）；GIF 先建全局调色板再逐帧编码。
/// </summary>
public static class RecordingExporter
{
    /// <summary>导出到 <paramref name="destination"/>（先写同目录下的隐藏临时文件，完成后再改名，失败不留半个文件）。</summary>
    public static async Task ExportAsync(ScreenRecording recording, string destination, IProgress<double>? progress, CancellationToken cancellation)
    {
        var directory = Path.GetDirectoryName(Path.GetFullPath(destination));
        if (string.IsNullOrEmpty(directory)) throw new ArgumentException("导出路径无效", nameof(destination));
        Directory.CreateDirectory(directory);
        var extension = recording.Options.Gif ? "gif" : "mp4";
        var output = Path.Combine(directory, $".PastePlus-{Guid.NewGuid():N}.{extension}");
        try
        {
            if (recording.Options.Gif)
            {
                await Task.Run(() => ExportGif(recording, output, progress, cancellation), cancellation);
            }
            else if (NeedsRender(recording, out var plan))
            {
                await RunOnMtaThread(() => RenderMp4(recording, plan, output, progress, cancellation));
            }
            else
            {
                await Task.Run(() => File.Copy(recording.VideoPath!, output, overwrite: true), cancellation);
                progress?.Report(1);
            }
            cancellation.ThrowIfCancellationRequested();
            File.Move(output, destination, overwrite: true);
        }
        catch
        {
            try { File.Delete(output); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
            throw;
        }
    }

    /// <summary>开了自动运镜时：有镜头、有要画的叠加层、或者临时文件比最终尺寸大，都要重新渲染。</summary>
    private static bool NeedsRender(ScreenRecording recording, out RecordingZoomPlan plan)
    {
        plan = new RecordingZoomPlan([], new RecordingCameraTrack(1, []));
        if (!recording.OverlaysPending) return false;
        var options = recording.Options;
        plan = RecordingAutoZoom.Plan(recording.Telemetry, options.Intensity, Math.Max(1, options.Fps), options.Sensitivity.TuningFor());
        Log.Info($"自动运镜 {plan.Summary} clicks={recording.Telemetry.Events.Count(item => item.Kind == RecordingInputKind.MouseDown)} size={recording.Width}x{recording.Height}");
        var overlays = options.Clicks && recording.Pulses.Count > 0 || options.Keys && recording.KeyChips.Count > 0;
        return !plan.IsIdentity || overlays || recording.Width != recording.OutputWidth || recording.Height != recording.OutputHeight;
    }

    private static unsafe void RenderMp4(ScreenRecording recording, RecordingZoomPlan plan, string output, IProgress<double>? progress, CancellationToken cancellation)
    {
        var options = recording.Options;
        var (sourceWidth, sourceHeight) = (recording.Width, recording.Height);
        var (width, height) = (recording.OutputWidth, recording.OutputHeight);
        var fps = Math.Max(1, options.Fps);
        var started = DateTime.UtcNow;
        using var reader = MediaReader.Open(recording.VideoPath!);
        using var writer = MediaWriter.CreateWithAudioPassthrough(output, width, height, fps,
            RecordingQuality.AverageBitrate(options.HighQuality, width, height, fps), reader.AudioType);
        using var surface = new ScreenGrabber.Surface(width, height);
        using var overlays = new OverlayRenderer(options.Accent);
        var resampler = new FrameResampler(width, height);
        var source = new byte[sourceWidth * sourceHeight * 4];
        var pointsWidth = Math.Max(recording.Telemetry.SelectionWidth, 1e-6);
        var pointsHeight = Math.Max(recording.Telemetry.SelectionHeight, 1e-6);
        var frameDuration = (long)Math.Round(1e7 / fps);
        IMFSample* audio = reader.ReadAudio(out var audioTime);
        var frames = 0;
        try
        {
            while (reader.ReadVideo(source, sourceWidth, sourceHeight, out var time))
            {
                cancellation.ThrowIfCancellationRequested();
                var seconds = time / 1e7;
                var camera = plan.Track.Sample(seconds);
                var (x, y, rawSpanX, rawSpanY) = camera.VisibleRect;
                var spanX = Math.Max(rawSpanX, 1e-6);
                var spanY = Math.Max(rawSpanY, 1e-6);
                resampler.Resample(source, sourceWidth, sourceHeight, sourceWidth * 4,
                    x * sourceWidth, y * sourceHeight, spanX * sourceWidth, spanY * sourceHeight, surface.Pixels);
                // 波纹跟着画面走（位置随镜头变换，大小在屏幕上不变）；按键提示固定在画面左下角。
                var pulses = options.Clicks ? RecordingOverlayState.Active(recording.Pulses, seconds) : [];
                var keys = options.Keys ? RecordingOverlayState.VisibleFromHistory(recording.KeyChips, seconds) : [];
                overlays.Draw(surface, pointsWidth, pointsHeight, pulses, keys, (px, py) =>
                    ((px / pointsWidth - x) / spanX * width, (py / pointsHeight - y) / spanY * height));
                writer.WriteVideo(surface.Pixels, time, frameDuration);
                // 音频和视频交错写入：写到比当前画面晚半秒为止。
                while (audio is not null && audioTime <= time + 5_000_000)
                {
                    writer.WriteAudioSample(audio);
                    MediaFoundation.Release(ref audio);
                    audio = reader.ReadAudio(out audioTime);
                }
                frames++;
                progress?.Report(Math.Min(0.99, frames / (double)Math.Max(1, recording.FrameCount)));
            }
            while (audio is not null)
            {
                writer.WriteAudioSample(audio);
                MediaFoundation.Release(ref audio);
                audio = reader.ReadAudio(out audioTime);
            }
            writer.Finish();
            progress?.Report(1);
            Log.Info($"自动运镜导出 {frames} 帧，{(DateTime.UtcNow - started).TotalSeconds:F1} 秒");
        }
        finally
        {
            MediaFoundation.Release(ref audio);
        }
    }

    /// <summary>
    /// GIF：第一遍在全部帧上抽样建调色板，第二遍逐帧量化编码；帧间隔按实际采集时刻换算成 1/100 秒，误差累积补偿。
    /// </summary>
    private static void ExportGif(ScreenRecording recording, string output, IProgress<double>? progress, CancellationToken cancellation)
    {
        var frames = recording.GifFrames;
        if (frames is null || frames.Count == 0) throw new InvalidOperationException(L("没有录到画面", "No frames were recorded"));
        using var reader = frames.OpenReader();
        var (width, height) = (recording.Width, recording.Height);
        var pixels = new byte[width * height * 4];
        var builder = new GifPalette.Builder(width, height, frames.Count);
        for (var index = 0; index < frames.Count; index++)
        {
            cancellation.ThrowIfCancellationRequested();
            reader.Read(index, pixels);
            builder.Add(pixels);
            progress?.Report(0.35 * (index + 1) / frames.Count);
        }
        var mapper = new GifColorMapper(builder.Build());
        using var stream = new FileStream(output, FileMode.CreateNew, FileAccess.Write, FileShare.None, 1 << 16);
        var encoder = new GifEncoder(stream, width, height, mapper);
        var emitted = 0;
        for (var index = 0; index < frames.Count; index++)
        {
            cancellation.ThrowIfCancellationRequested();
            reader.Read(index, pixels);
            var next = index + 1 < frames.Count ? frames.TimeAt(index + 1) : recording.Duration;
            var target = (int)Math.Round(next * 100);
            var delay = Math.Max(2, target - emitted);
            emitted += delay;
            encoder.AddFrame(pixels, delay);
            progress?.Report(0.35 + 0.65 * (index + 1) / frames.Count);
        }
        encoder.Finish();
    }

    /// <summary>Media Foundation 的读写器要在 MTA 线程上用；界面线程是 STA。</summary>
    private static unsafe Task RunOnMtaThread(Action action)
    {
        var completion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            var comInitialized = PInvoke.CoInitializeEx(null, COINIT.COINIT_MULTITHREADED).Succeeded;
            try { action(); completion.SetResult(); }
            catch (OperationCanceledException) { completion.SetCanceled(); }
            catch (Exception error) { completion.SetException(error); }
            finally { if (comInitialized) PInvoke.CoUninitialize(); }
        }) { IsBackground = true, Name = "PastePlus 录屏导出" };
        thread.SetApartmentState(ApartmentState.MTA);
        thread.Start();
        return completion.Task;
    }
}
