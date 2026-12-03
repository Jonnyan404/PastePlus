using System.Buffers.Binary;
using PastePlus.Core.Presentation;
using PastePlus.Core.Recording;

namespace PastePlus.Tests;

public sealed class CoreMediaAuditRegressionTests
{
    private static byte[] TexturedPage(int width, int height)
    {
        var random = new Random(42);
        var page = new byte[width * height * 4];
        var y = 0;
        while (y < height)
        {
            var rows = 6 + random.Next(12);
            var bg = (byte)(210 + random.Next(40));
            var start = random.Next(2, Math.Max(3, width / 4));
            var length = random.Next(Math.Max(4, width / 4), Math.Max(5, width - start));
            var ink = (B: (byte)random.Next(10, 100), G: (byte)random.Next(10, 100), R: (byte)random.Next(10, 100));
            var phase = random.Next(500);
            for (var row = 0; row < rows && y < height; row++, y++)
            for (var x = 0; x < width; x++)
            {
                var offset = (y * width + x) * 4;
                var draw = row > 1 && row < rows - 1 && x >= start && x < start + length && (x * 7 + phase + row / 2) % 9 > 2;
                page[offset] = draw ? ink.B : bg;
                page[offset + 1] = draw ? ink.G : bg;
                page[offset + 2] = draw ? ink.R : bg;
                page[offset + 3] = 255;
            }
        }
        return page;
    }

    private static byte[] SliceFrame(byte[] page, int width, int viewHeight, int offset)
    {
        var frame = new byte[width * viewHeight * 4];
        Buffer.BlockCopy(page, offset * width * 4, frame, 0, frame.Length);
        return frame;
    }

    [Fact]
    public void ScrollingCaptureEmptyPreviewReturnsValidBuffer()
    {
        var session = new ScrollingCaptureSession(64, 48);
        var (pixels, width, height) = session.Preview();
        Assert.Equal(1, width);
        Assert.Equal(1, height);
        Assert.Equal(4, pixels.Length);
    }

    [Fact]
    public void ScrollingCaptureTruncationCopiesContiguousTopRows()
    {
        const int width = 32;
        const int view = 400;
        var page = TexturedPage(width, ScrollingCapturePolicy.MaxOutputHeight + 600);
        var session = new ScrollingCaptureSession(width, view);

        for (var offset = 0; offset <= 15_900; offset += 300)
            Assert.Equal(ScrollingStep.Kept, session.Accept(SliceFrame(page, width, view, offset)));

        Assert.Equal(16_300, session.Height);
        // 这一帧有 200 行新内容，但离 16384 上限只剩 84 行：必须取新内容顶部的 84 行保持连续。
        Assert.Equal(ScrollingStep.Limit, session.Accept(SliceFrame(page, width, view, 16_100)));
        Assert.True(session.Truncated);
        Assert.Equal(ScrollingCapturePolicy.MaxOutputHeight, session.Height);

        var composed = session.Compose(out var composedHeight);
        Assert.Equal(ScrollingCapturePolicy.MaxOutputHeight, composedHeight);
        Assert.Equal(
            page.AsSpan(0, ScrollingCapturePolicy.MaxOutputHeight * width * 4).ToArray(),
            composed);
    }

    [Fact]
    public void ScrollingCaptureEnforcesMaxStrips()
    {
        const int width = 32;
        const int view = 40;
        var page = TexturedPage(width, 2000);
        var session = new ScrollingCaptureSession(width, view);

        for (var strip = 0; strip < ScrollingCapturePolicy.MaxStrips - 1; strip++)
            Assert.Equal(ScrollingStep.Kept, session.Accept(SliceFrame(page, width, view, strip * 2)));

        Assert.Equal(ScrollingStep.Limit, session.Accept(SliceFrame(page, width, view, (ScrollingCapturePolicy.MaxStrips - 1) * 2)));
        Assert.Equal(ScrollingCapturePolicy.MaxStrips, session.Strips);
        Assert.True(session.Truncated);

        var heightAtLimit = session.Height;
        Assert.Equal(ScrollingStep.Waiting, session.Accept(SliceFrame(page, width, view, ScrollingCapturePolicy.MaxStrips * 2)));
        Assert.Equal(ScrollingCapturePolicy.MaxStrips, session.Strips);
        Assert.Equal(heightAtLimit, session.Height);
    }

    [Theory]
    [InlineData(0, 2)]
    [InlineData(-48000, 2)]
    [InlineData(48000, 0)]
    [InlineData(48000, -1)]
    public void AudioResamplerRejectsNonPositiveRateOrChannels(int rate, int channels) =>
        Assert.Throws<ArgumentOutOfRangeException>(() => new AudioResampler(rate, channels));

    [Fact]
    public void AudioResamplerDoesNotDuplicateFirstSample()
    {
        var resampler = new AudioResampler(48000, 1);
        var output = new List<float>();
        resampler.Process([0.1f, 0.2f, 0.3f], output);
        Assert.Equal([0.1f, 0.1f, 0.2f, 0.2f, 0.3f, 0.3f], output);
    }

    [Fact]
    public void AudioMixerSoftClipHandlesNonFiniteValues()
    {
        Assert.Equal(1f, AudioMixer.SoftClip(float.PositiveInfinity));
        Assert.Equal(-1f, AudioMixer.SoftClip(float.NegativeInfinity));
        Assert.Equal(0f, AudioMixer.SoftClip(float.NaN));
        Assert.True(float.IsFinite(AudioMixer.SoftClip(float.MaxValue)));
    }

    [Fact]
    public void RecordingQualityHighResHighFpsDoesNotOverflow()
    {
        var bitrate = RecordingQuality.AverageBitrate(true, 8000, 8000, 60);
        Assert.Equal(1_152_000_000, bitrate);

        var extreme = RecordingQuality.AverageBitrate(true, 20000, 20000, 60);
        Assert.True(extreme > 0);
    }

    [Theory]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    [InlineData(double.NegativeInfinity)]
    public void CameraTrackAndSampleHandleNonFiniteValues(double bad)
    {
        var telemetry = new RecordingTelemetry([], [new(0.5, RecordingInputKind.MouseDown, 0.5, 0.5, RecordingMouseButton.Left)], bad, 1920, 1080);
        var shots = new List<RecordingZoomShot> { new(0, 1, 0.5, 0.5, 0.5, 1.8) };

        Assert.Empty(RecordingAutoZoom.Shots(telemetry, RecordingZoomIntensity.Standard));
        Assert.Empty(RecordingAutoZoom.CameraTrack(telemetry, shots, 30).Keyframes);

        var nonEmptyTrack = new RecordingCameraTrack(30, [new(0, 1.0, 0.5, 0.5), new(1, 1.8, 0.4, 0.6)]);
        foreach (var track in new[] { new RecordingCameraTrack(30, []), nonEmptyTrack })
        {
            var sample = track.Sample(bad);
            Assert.True(double.IsFinite(sample.Time));
            Assert.True(double.IsFinite(sample.Scale));
            Assert.True(double.IsFinite(sample.CenterX));
            Assert.True(double.IsFinite(sample.CenterY));
        }
    }

    [Fact]
    public void AddKeyWhitespaceDoesNotDuplicateHistoryAndBinarySearchMatchesBoundaries()
    {
        var state = new RecordingOverlayState();
        state.AddKey("Ctrl+C", 1.0);
        state.AddKey("   ", 1.1);
        state.AddKey("", 1.2);
        var history = state.History();
        var single = Assert.Single(history.Keys);
        Assert.Equal("Ctrl+C", single.Label);

        // 精确 1.0s 边界（2.0 - 1.0 == 1.0）以及非整数时刻都能命中。
        var boundaryHistory = new List<RecordingKeyChip>
        {
            new("A", 0.5),
            new("B", 1.0),
            new("C", 1.5),
            new("D", 3.0),
        };
        var visible = RecordingOverlayState.VisibleFromHistory(boundaryHistory, 2.0);
        Assert.Equal(["B", "C"], visible.Select(item => item.Chip.Label));

        // 超过 5 条并发时只保留最后 5 条。
        var many = Enumerable.Range(0, 8).Select(i => new RecordingKeyChip($"K{i}", 10.0 + i * 0.05)).ToList();
        var topFive = RecordingOverlayState.VisibleFromHistory(many, 10.5);
        Assert.Equal(["K3", "K4", "K5", "K6", "K7"], topFive.Select(item => item.Chip.Label));

        var pulses = new List<RecordingClickPulse>
        {
            new(10, 10, RecordingMouseButton.Left, 0.5),
            new(20, 20, RecordingMouseButton.Left, 1.0),
            new(30, 30, RecordingMouseButton.Right, 1.2),
            new(40, 40, RecordingMouseButton.Left, 2.0),
        };
        var active = RecordingOverlayState.Active(pulses, 1.22);
        Assert.Equal([20, 30], active.Select(item => item.Pulse.X));
    }

    [Fact]
    public void GifEncoderGuardsAfterFinishAndSplitsLongDelays()
    {
        var frame = new byte[8 * 8 * 4];
        for (var i = 0; i < frame.Length; i += 4) { frame[i] = 40; frame[i + 1] = 120; frame[i + 2] = 200; frame[i + 3] = 255; }

        var builder = new GifPalette.Builder(8, 8, 1);
        builder.Add(frame);
        var mapper = new GifColorMapper(builder.Build());
        Assert.InRange(mapper.Map(-50, 300, 128), 0, 254);

        using var stream = new MemoryStream();
        using var encoder = new GifEncoder(stream, 8, 8, mapper);
        encoder.AddFrame(frame, 40_000);
        encoder.AddFrame(frame, 40_000);
        encoder.Finish();

        Assert.Throws<ObjectDisposedException>(() => encoder.AddFrame(frame, 10));

        var delays = ReadGifFrameDelays(stream.ToArray());
        Assert.Equal([65535, 14465], delays);
    }

    [Fact]
    public void GifFrameSpoolDisposeCompletesWriting()
    {
        var dir = Path.Combine(Path.GetTempPath(), "PastePlus-spool-dispose-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            var path = Path.Combine(dir, "frames.bin");
            var data = new byte[64];
            Array.Fill(data, (byte)7);
            GifFrameSpool spool;
            using (spool = GifFrameSpool.Create(path, data.Length))
            {
                spool.Append(data, 0.0);
            }
            var readBack = new byte[data.Length];
            using var reader = spool.OpenReader();
            reader.Read(0, readBack);
            Assert.Equal(data, readBack);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void FrameResamplerCachedMatchesUncachedAndValidatesInputs()
    {
        const int srcW = 48, srcH = 36, dstW = 20, dstH = 15;
        var source = new byte[srcW * srcH * 4];
        new Random(99).NextBytes(source);
        for (var i = 3; i < source.Length; i += 4) source[i] = 255;

        var cached = new FrameResampler(dstW, dstH);
        var out1 = new byte[dstW * dstH * 4];
        var out2 = new byte[dstW * dstH * 4];
        var out3 = new byte[dstW * dstH * 4];
        var fresh = new byte[dstW * dstH * 4];

        cached.Resample(source, srcW, srcH, srcW * 4, 2.25, 1.5, 30.5, 22.0, out1);
        cached.Resample(source, srcW, srcH, srcW * 4, 2.25, 1.5, 30.5, 22.0, out2);
        new FrameResampler(dstW, dstH).Resample(source, srcW, srcH, srcW * 4, 2.25, 1.5, 30.5, 22.0, fresh);
        Assert.Equal(fresh, out1);
        Assert.Equal(fresh, out2);

        // 稳态重复同样裁剪参数不应产生托管堆分配。
        var allocBefore = GC.GetAllocatedBytesForCurrentThread();
        cached.Resample(source, srcW, srcH, srcW * 4, 2.25, 1.5, 30.5, 22.0, out3);
        var allocAfter = GC.GetAllocatedBytesForCurrentThread();
        Assert.Equal(0, allocAfter - allocBefore);

        // 切到新裁剪再切回，仍然一致且处理退化（极小/边界外）裁剪不抛错。
        cached.Resample(source, srcW, srcH, srcW * 4, -5, -5, 0, 0, out3);
        new FrameResampler(dstW, dstH).Resample(source, srcW, srcH, srcW * 4, -5, -5, 0, 0, fresh);
        Assert.Equal(fresh, out3);

        Assert.Throws<ArgumentOutOfRangeException>(() => cached.Resample(source, 0, srcH, srcW * 4, 0, 0, 10, 10, out3));
        Assert.Throws<ArgumentOutOfRangeException>(() => cached.Resample(source, srcW, 0, srcW * 4, 0, 0, 10, 10, out3));
        Assert.Throws<ArgumentOutOfRangeException>(() => cached.Resample(source, srcW, srcH, srcW * 4, double.NaN, 0, 10, 10, out3));
        Assert.Throws<ArgumentOutOfRangeException>(() => cached.Resample(source, srcW, srcH, srcW * 4, 0, 0, double.PositiveInfinity, 10, out3));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(-1)]
    [InlineData(double.NaN)]
    [InlineData(double.PositiveInfinity)]
    public void ScreenshotOutputValidatesScale(double scale)
    {
        var source = new byte[4 * 4 * 4];
        Assert.Throws<ArgumentOutOfRangeException>(() => new ScreenshotOutput().Apply(source, 4, 4, scale));
    }

    [Fact]
    public void ScreenshotOutputFastCopyPreservesInteriorAndBlendsTransparency()
    {
        const int width = 32, height = 24;
        var source = new byte[width * height * 4];
        for (var i = 0; i < source.Length; i += 4)
        {
            source[i] = (byte)(i % 251);
            source[i + 1] = (byte)((i * 3) % 251);
            source[i + 2] = (byte)((i * 7) % 251);
            source[i + 3] = 255;
        }
        // 中央留一个半透明像素，确认快速拷贝路径不会漏混阴影和背景。
        var mid = (12 * width + 16) * 4;
        source[mid + 3] = 128;

        var styled = new ScreenshotOutput(Radius: 5, Padding: 6, Shadow: true, Background: 0x80204060).Apply(source, width, height, 1.5);
        var padding = 9; // round(6 * 1.5)
        // 非半透明的内部像素应逐字节保留。
        var opaqueCheck = (10 * width + 10) * 4;
        var dstOpaque = ((10 + padding) * styled.Width + (10 + padding)) * 4;
        Assert.Equal(source[opaqueCheck..(opaqueCheck + 4)], styled.Pixels[dstOpaque..(dstOpaque + 4)]);
        // 半透明内部像素被背景和阴影混合后不透明度高于 128。
        var dstMid = ((12 + padding) * styled.Width + (16 + padding)) * 4;
        Assert.True(styled.Pixels[dstMid + 3] > 128);
    }

    private static List<int> ReadGifFrameDelays(byte[] gif)
    {
        var delays = new List<int>();
        var position = 13 + 768;
        var currentDelay = 0;
        while (position < gif.Length)
        {
            var marker = gif[position++];
            if (marker == 0x3B) break;
            if (marker == 0x21)
            {
                var label = gif[position++];
                if (label == 0xF9) currentDelay = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position + 2));
                while (gif[position] != 0) position += gif[position] + 1;
                position++;
                continue;
            }
            Assert.Equal(0x2C, marker);
            position += 10; // image descriptor (9) + lzw minimum code size (1)
            while (gif[position] != 0) position += gif[position] + 1;
            position++;
            delays.Add(currentDelay);
        }
        return delays;
    }
}
