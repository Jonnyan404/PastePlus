using System.Globalization;

namespace PastePlus.Core.Recording;

/// <summary>
/// 录屏画质、输出尺寸与占用估算，移植 mac ScreenRecordQuality / ScreenRecordExportScale / ScreenRecordStorageEstimate。
/// </summary>
public static class RecordingQuality
{
    public const double GifMaxEdge = 800;
    public const int GifMaxFps = 15;
    public static readonly int[] FrameRates = [10, 15, 24, 30, 60];
    public static readonly int[] DurationPresets = [5, 10, 15, 30, 60, 120];
    /// <summary>估算超过这个值时提醒用户（mac largeThresholdBytes）。</summary>
    public const long LargeEstimateBytes = 1_000_000_000;

    /// <summary>MP4 最长边：高画质 3840，低画质 1920。</summary>
    public static double Mp4MaxEdge(bool highQuality) => highQuality ? 3840 : 1920;

    /// <summary>平均码率：max(下限, 宽×高×每像素比特)；30 帧以上提高一半（帧间预测让翻倍没必要）。</summary>
    public static int AverageBitrate(bool highQuality, int width, int height, int framesPerSecond = 30)
    {
        var minimum = highQuality ? 8_000_000 : 1_200_000;
        var bitsPerPixel = highQuality ? 12 : 4;
        var basis = (int)Math.Min(int.MaxValue / 2, Math.Max(minimum, (long)width * height * bitsPerPixel));
        return framesPerSecond > 30 ? (int)Math.Min(int.MaxValue, (long)basis * 3 / 2) : basis;
    }

    public static int ClampFps(int value) => FrameRates.Contains(value) ? value : FrameRates.MinBy(rate => Math.Abs(rate - value));

    public static double ClampDuration(double seconds) => double.IsFinite(seconds) ? Math.Clamp(seconds, 1, 1800) : 5;

    /// <summary>按最长边等比缩小（不放大），宽高取偶数（H.264 要求）。</summary>
    public static (int Width, int Height, double Scale) Fit(double width, double height, double maxEdge)
    {
        var w = Math.Max(width, 1);
        var h = Math.Max(height, 1);
        var longest = Math.Max(w, h);
        var scale = longest > maxEdge ? maxEdge / longest : 1;
        var outWidth = Math.Max(1, (int)Math.Round(w * scale, MidpointRounding.AwayFromZero));
        var outHeight = Math.Max(1, (int)Math.Round(h * scale, MidpointRounding.AwayFromZero));
        return (Math.Max(2, outWidth - outWidth % 2), Math.Max(2, outHeight - outHeight % 2), scale);
    }

    /// <summary>
    /// 大致占用：MP4 按码率 × 时长；GIF 按临时帧（每像素 4 字节 × 帧数）估算，导出后的 GIF 会小得多。
    /// </summary>
    public static (long Bytes, bool GifTemporary) Estimate(double durationSeconds, int framesPerSecond, bool gif, bool highQuality, int pixelWidth, int pixelHeight)
    {
        var duration = ClampDuration(durationSeconds);
        if (gif)
        {
            var fps = Math.Min(ClampFps(framesPerSecond), GifMaxFps);
            var frames = Math.Max(1, (int)Math.Ceiling(duration * fps));
            var fit = Fit(pixelWidth, pixelHeight, GifMaxEdge);
            return ((long)frames * Math.Max(fit.Width, 1) * Math.Max(fit.Height, 1) * 4, true);
        }
        var size = Fit(pixelWidth, pixelHeight, Mp4MaxEdge(highQuality));
        var bitrate = AverageBitrate(highQuality, Math.Max(size.Width, 2), Math.Max(size.Height, 2), ClampFps(framesPerSecond));
        return ((long)Math.Round(bitrate / 8.0 * duration), false);
    }

    /// <summary>与 mac formatBytes 相同：≥1 GB 保留一位小数，MB / KB 取整。</summary>
    public static string FormatBytes(long bytes)
    {
        var value = Math.Max(bytes, 0);
        const long kib = 1024, mib = kib * 1024, gib = mib * 1024;
        if (value >= gib) return (Math.Round(value / (double)gib * 10) / 10).ToString("0.0", CultureInfo.InvariantCulture) + " GB";
        if (value >= mib) return Math.Max((int)Math.Round(value / (double)mib), 1) + " MB";
        if (value >= kib) return Math.Max((int)Math.Round(value / (double)kib), 1) + " KB";
        return value + " B";
    }

    /// <summary>录屏浮条上的时间：一分钟内写 3s，之后写 1:05（mac formatClock）。</summary>
    public static string Clock(double seconds)
    {
        var whole = (int)Math.Floor(Math.Max(0, seconds));
        return whole < 60 ? $"{whole}s" : $"{whole / 60}:{whole % 60:00}";
    }
}
