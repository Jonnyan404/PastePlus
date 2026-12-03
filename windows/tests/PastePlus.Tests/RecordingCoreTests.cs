using PastePlus.Core.Recording;

namespace PastePlus.Tests;

/// <summary>录屏的纯逻辑：叠加规则、画质估算、帧绘制与缩放。</summary>
public sealed class RecordingCoreTests
{
    [Fact]
    public void ClickPulseMatchesMacTiming()
    {
        var pulse = new RecordingClickPulse(10, 20, RecordingMouseButton.Left, 1.0);
        Assert.Null(pulse.Progress(0.99));
        Assert.Equal(0, pulse.Progress(1.0));
        Assert.Equal(0.5, pulse.Progress(1.11)!.Value, 6);
        Assert.Null(pulse.Progress(1.23));
        Assert.Equal(5.5, RecordingClickPulse.RingRadius(0), 6);
        Assert.Equal(22, RecordingClickPulse.RingRadius(1), 6);
        Assert.Equal(0.75, RecordingClickPulse.RingOpacity(0), 6);
        Assert.Equal(0, RecordingClickPulse.RingOpacity(1), 6);
    }

    [Fact]
    public void KeyChipsFadeAndKeepLastFive()
    {
        var chips = new List<RecordingKeyChip>();
        for (var index = 0; index < 7; index++) chips = RecordingKeyHud.Append(chips, $"Ctrl+{index}", index * 0.1);
        Assert.Equal(5, chips.Count);
        Assert.Equal("Ctrl+2", chips[0].Label);
        Assert.Equal(1, chips[^1].Opacity(0.6 + 0.5));
        Assert.Equal(0.5, chips[^1].Opacity(0.6 + 0.9)!.Value, 6);
        Assert.Null(chips[^1].Opacity(0.6 + 1.01));
        // 空白标签不加。
        Assert.Equal(5, RecordingKeyHud.Append(chips, "  ", 0.7).Count);
    }

    [Theory]
    [InlineData(0x41, false, false)] // 单独的字母：可能是密码，不显示
    [InlineData(0x41, true, true)]   // Ctrl+A
    [InlineData(0x0D, false, true)]  // Enter
    [InlineData(0x25, false, true)]  // ←
    [InlineData(0x70, false, true)]  // F1
    [InlineData(0x1B, true, false)]  // Esc：录屏控制键
    [InlineData(0x20, true, false)]  // 空格：录屏控制键
    [InlineData(0x11, true, false)]  // 单独的 Ctrl
    public void KeyHudShowsOnlyMeaningfulKeys(int key, bool modifier, bool expected) =>
        Assert.Equal(expected, RecordingKeyHud.ShouldDisplay(key, modifier));

    [Fact]
    public void ShiftAloneNeverRevealsPrintableKeys()
    {
        // 密码里的大写字母（Shift+H）不能出现在录屏里；Shift+Tab、Ctrl+Shift+V 照常显示。
        Assert.False(RecordingKeyHud.ShouldDisplay(0x48, RecordingKeyHud.HasMeaningfulModifier(control: false, alt: false, windows: false)));
        Assert.True(RecordingKeyHud.ShouldDisplay(0x09, RecordingKeyHud.HasMeaningfulModifier(control: false, alt: false, windows: false)));
        Assert.True(RecordingKeyHud.ShouldDisplay(0x56, RecordingKeyHud.HasMeaningfulModifier(control: true, alt: false, windows: false)));
    }

    [Fact]
    public void KeyLabelsUseWindowsNames()
    {
        Assert.Equal("Ctrl+Shift+V", RecordingKeyHud.Label(0x56, control: true, alt: false, shift: true, windows: false));
        Assert.Equal("Alt+F4", RecordingKeyHud.Label(0x73, control: false, alt: true, shift: false, windows: false));
        Assert.Equal("Win+→", RecordingKeyHud.Label(0x27, control: false, alt: false, shift: false, windows: true));
        Assert.Equal("Enter", RecordingKeyHud.Label(0x0D, false, false, false, false));
    }

    [Fact]
    public void OverlayHistoryReplaysVisibleKeys()
    {
        var state = new RecordingOverlayState();
        state.AddKey("Ctrl+C", 1.0);
        state.AddKey("Ctrl+V", 1.5);
        state.AddClick(new(5, 5, RecordingMouseButton.Right, 1.6));
        var (pulses, keys) = state.Snapshot(1.7);
        Assert.Single(pulses);
        Assert.Equal(["Ctrl+C", "Ctrl+V"], keys.Select(item => item.Chip.Label));
        var history = state.History();
        Assert.Equal(["Ctrl+V"], RecordingOverlayState.VisibleFromHistory(history.Keys, 2.2).Select(item => item.Chip.Label));
    }

    [Fact]
    public void QualityAndEstimatesMatchMac()
    {
        Assert.Equal(8_000_000, RecordingQuality.AverageBitrate(true, 640, 360));
        Assert.Equal(1920 * 1080 * 12, RecordingQuality.AverageBitrate(true, 1920, 1080));
        Assert.Equal(1920 * 1080 * 12 * 3 / 2, RecordingQuality.AverageBitrate(true, 1920, 1080, 60));
        Assert.Equal(1_200_000, RecordingQuality.AverageBitrate(false, 320, 200));
        Assert.Equal((1920, 1080, 0.5), RecordingQuality.Fit(3840, 2160, 1920));
        var gif = RecordingQuality.Fit(1601, 901, 800);
        Assert.Equal((800, 450), (gif.Width, gif.Height));
        var small = RecordingQuality.Fit(101, 51, 1920);
        Assert.Equal((100, 50), (small.Width, small.Height)); // 只取偶数，不放大
        Assert.Equal(15, RecordingQuality.ClampFps(14));
        Assert.Equal(60, RecordingQuality.ClampFps(90));
        Assert.Equal("1.0 GB", RecordingQuality.FormatBytes(1024L * 1024 * 1024));
        Assert.Equal("12 MB", RecordingQuality.FormatBytes(12L * 1024 * 1024 + 100));
        Assert.Equal("3 KB", RecordingQuality.FormatBytes(3000));
        Assert.Equal("3s", RecordingQuality.Clock(3.9));
        Assert.Equal("1:05", RecordingQuality.Clock(65));
        var (gifBytes, temporary) = RecordingQuality.Estimate(10, 30, gif: true, highQuality: true, 1600, 900);
        Assert.True(temporary);
        Assert.Equal(150L * 800 * 450 * 4, gifBytes); // GIF 最多 15 帧、最长边 800
        var (mp4Bytes, _) = RecordingQuality.Estimate(10, 30, gif: false, highQuality: false, 1920, 1080);
        Assert.Equal((long)Math.Round(1920 * 1080 * 4 / 8.0 * 10), mp4Bytes);
    }

    [Fact]
    public void CanvasBlendsCirclesAndRoundedRects()
    {
        const int width = 40, height = 40;
        var pixels = new byte[width * height * 4];
        var canvas = new FrameCanvas(pixels, width, height, width * 4);
        canvas.FillCircle(20, 20, 6, 255, 0, 0, 1);
        Assert.Equal(255, pixels[(20 * width + 20) * 4 + 2]);
        Assert.Equal(0, pixels[(2 * width + 2) * 4 + 2]);
        canvas.StrokeCircle(20, 20, 15, 2, 0, 255, 0, 1, dash: (4, 3));
        var lit = 0;
        for (var x = 0; x < width; x++) if (pixels[(5 * width + x) * 4 + 1] > 128) lit++;
        Assert.InRange(lit, 1, 12); // 圆环顶部有线段，但虚线有空隙
        canvas.FillRoundedRect(2, 30, 20, 8, 4, 10, 10, 10, 0.78, stroke: (255, 255, 255, 0.18));
        Assert.InRange(pixels[(34 * width + 12) * 4], 7, 9);
    }

    [Fact]
    public void ResamplerKeepsSolidColorsAndAveragesWhenShrinking()
    {
        const int width = 64, height = 32;
        var solid = new byte[width * height * 4];
        for (var offset = 0; offset < solid.Length; offset += 4) { solid[offset] = 12; solid[offset + 1] = 200; solid[offset + 2] = 77; solid[offset + 3] = 255; }
        var target = new byte[30 * 14 * 4];
        new FrameResampler(30, 14).Resample(solid, width, height, width * 4, 3.5, 2.25, 40, 20, target);
        for (var offset = 0; offset < target.Length; offset += 4) Assert.Equal([12, 200, 77, 255], target[offset..(offset + 4)]);

        var checker = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
        {
            var value = (byte)((x + y) % 2 == 0 ? 255 : 0);
            var offset = (y * width + x) * 4;
            checker[offset] = checker[offset + 1] = checker[offset + 2] = value; checker[offset + 3] = 255;
        }
        var half = new byte[16 * 8 * 4];
        new FrameResampler(16, 8).Resample(checker, width, height, width * 4, 0, 0, width, height, half);
        // 缩小 4 倍的棋盘格应接近中灰，而不是黑白闪烁（摩尔纹）。
        for (var offset = 0; offset < half.Length; offset += 4) Assert.InRange(half[offset], 100, 155);
    }

    [Fact]
    public void ResamplerIdentityCopiesPixels()
    {
        var random = new Random(3);
        var source = new byte[10 * 6 * 4];
        random.NextBytes(source);
        for (var offset = 3; offset < source.Length; offset += 4) source[offset] = 255;
        var target = new byte[source.Length];
        new FrameResampler(10, 6).Resample(source, 10, 6, 40, 0, 0, 10, 6, target);
        Assert.Equal(source, target);
    }
}

public sealed class AudioMixerTests
{
    private static float[] Tone(int frames, float value)
    {
        var samples = new float[frames * 2];
        Array.Fill(samples, value);
        return samples;
    }

    [Fact]
    public void MixesSourcesOnTheRecordingClock()
    {
        var mixer = new AudioMixer(2, TimeSpan.FromMilliseconds(100));
        mixer.Push(0, Tone(4800, 0.2f), startFrame: 0);
        mixer.Push(1, Tone(2400, 0.3f), startFrame: 2400); // 晚开始 50 ms 的麦克风
        var output = new float[48000 * 2];
        // 现在是第 9600 帧：延迟 100 ms（4800 帧）之后能混出前 4800 帧。
        var written = mixer.Read(9600, output);
        Assert.Equal(4800, written);
        Assert.Equal(0.2f, output[0], 5);
        Assert.Equal(0.5f, output[3000 * 2], 5);
        Assert.Equal(4800, mixer.WrittenFrames);
    }

    [Fact]
    public void SilentGapsAreFilledAndLateDataIsDropped()
    {
        var mixer = new AudioMixer(1, TimeSpan.Zero);
        mixer.Push(0, Tone(480, 0.5f), startFrame: 0);
        mixer.Push(0, Tone(480, 0.5f), startFrame: 4800); // 中间 90 ms 系统没出声
        var output = new float[10000 * 2];
        Assert.Equal(5280, mixer.Read(5280, output));
        Assert.Equal(0.5f, output[100 * 2], 5);
        Assert.Equal(0f, output[2000 * 2], 5);
        Assert.Equal(0.5f, output[5000 * 2], 5);
        // 已经写出的时间段又来了数据：太晚了，丢掉。
        mixer.Push(0, Tone(480, 0.9f), startFrame: 4000);
        Assert.Equal(0, mixer.Read(5280, output));
        mixer.Push(0, Tone(480, 0.25f), startFrame: 5280);
        Assert.Equal(480, mixer.Read(5760, output));
        Assert.Equal(0.25f, output[0], 5);
    }

    [Fact]
    public void FlushWritesEverythingAndClipsSoftly()
    {
        var mixer = new AudioMixer(2);
        mixer.Push(0, Tone(100, 0.8f), 0);
        mixer.Push(1, Tone(100, 0.8f), 0);
        var output = new float[200];
        Assert.Equal(0, mixer.Read(100, output));
        Assert.Equal(100, mixer.Read(100, output, flush: true));
        Assert.InRange(output[0], 0.95f, 1.0f);
        Assert.Equal(0.5f, AudioMixer.SoftClip(0.5f));
    }

    [Fact]
    public void ResamplerConvertsRateAndChannels()
    {
        var resampler = new AudioResampler(44100, 1);
        var output = new List<float>();
        resampler.Process(Enumerable.Repeat(0.25f, 44100).ToArray(), output);
        Assert.InRange(output.Count / 2, 47990, 48010);
        Assert.All(output, sample => Assert.Equal(0.25f, sample, 5));
    }
}

public sealed class FileRecordSummaryTests
{
    private static readonly Dictionary<string, PastePlus.Core.Presentation.FileItemInfo> Disk = new()
    {
        [@"C:\a\report.pdf"] = new(true, false, 2_000_000),
        [@"C:\a\notes.pdf"] = new(true, false, 500_000),
        [@"C:\a\photos"] = new(true, true, null),
        [@"C:\a\gone.txt"] = new(false, false, null),
    };

    private static PastePlus.Core.Presentation.FileItemInfo Info(string path) => Disk.GetValueOrDefault(path);

    [Fact]
    public void SameTypeShowsExtensionAndTotalSize()
    {
        var summary = PastePlus.Core.Presentation.FileRecordSummary.For([@"C:\a\report.pdf", @"C:\a\notes.pdf"], Info);
        Assert.Equal("PDF", summary.TypeTitle);
        Assert.Equal(PastePlus.Core.Records.ClipboardRecordFactory.FormatBytes(2_500_000), summary.SizeText);
        Assert.False(summary.IsMissing);
        Assert.True(summary.FirstExists);
    }

    [Fact]
    public void MixedTypesFoldersAndMissingFiles()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var mixed = PastePlus.Core.Presentation.FileRecordSummary.For([@"C:\a\gone.txt", @"C:\a\photos", @"C:\a\report.pdf"], Info);
        Assert.Equal("多个项目", mixed.TypeTitle);
        Assert.True(mixed.IsMissing);
        Assert.False(mixed.FirstExists);
        var folder = PastePlus.Core.Presentation.FileRecordSummary.For([@"C:\a\photos"], Info);
        Assert.Equal("文件夹", folder.TypeTitle);
        Assert.Null(folder.SizeText);
        var gone = PastePlus.Core.Presentation.FileRecordSummary.For([@"C:\a\gone.txt"], Info);
        Assert.Equal("文件已不存在", gone.TypeTitle);
        Assert.True(gone.IsMissing);
    }
}
