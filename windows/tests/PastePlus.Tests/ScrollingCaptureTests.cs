using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

/// <summary>长截图拼接（mac ScrollingCaptureModels 的移植）：用一张合成的长页面模拟滚动取帧。</summary>
public sealed class ScrollingCaptureTests
{
    private const int Width = 160;
    private const int View = 300;
    private const int Footer = 36;

    /// <summary>有纹理的长页面：一行行“文字”的位置、长度、颜色都随机，再穿插图片块，像真实网页一样不重复。</summary>
    private static byte[] Page(int height)
    {
        var random = new Random(11);
        var page = new byte[Width * height * 4];
        var y = 0;
        while (y < height)
        {
            var kind = random.Next(5);
            var rows = kind == 0 ? 30 + random.Next(50) : 8 + random.Next(14);
            var background = (byte)(225 + random.Next(30));
            var start = random.Next(4, 40);
            var length = random.Next(30, Width - start);
            var ink = (B: (byte)random.Next(20, 120), G: (byte)random.Next(20, 120), R: (byte)random.Next(20, 120));
            var phase = random.Next(1000);
            for (var row = 0; row < rows && y < height; row++, y++)
            for (var x = 0; x < Width; x++)
            {
                var offset = (y * Width + x) * 4;
                byte b = background, g = background, r = background;
                if (kind == 0 && x >= start && x < start + length)
                {
                    // 图片块：平滑渐变 + 条纹
                    b = (byte)((x * 3 + row * 5 + phase) % 256); g = (byte)((row * 7 + phase) % 256); r = (byte)((x + phase) % 256);
                }
                else if (kind != 0 && row > 2 && row < rows - 2 && x >= start && x < start + length && (x * 7 + phase + row / 3) % 11 > 3)
                {
                    (b, g, r) = ink; // 一行“文字”
                }
                page[offset] = b; page[offset + 1] = g; page[offset + 2] = r; page[offset + 3] = 255;
            }
        }
        return page;
    }

    /// <summary>页面里从 <paramref name="offset"/> 开始的一屏，底部 <see cref="Footer"/> 行是不动的工具栏。</summary>
    private static byte[] Frame(byte[] page, int offset, bool footer = true)
    {
        var frame = new byte[Width * View * 4];
        Buffer.BlockCopy(page, offset * Width * 4, frame, 0, Width * View * 4);
        if (!footer) return frame;
        for (var y = View - Footer; y < View; y++)
        for (var x = 0; x < Width; x++)
        {
            var i = (y * Width + x) * 4;
            var icon = x % 30 < 12 && y > View - Footer + 8 && y < View - 8;
            frame[i] = (byte)(icon ? 250 : 30); frame[i + 1] = (byte)(icon ? 120 : 32); frame[i + 2] = (byte)(icon ? 20 : 36); frame[i + 3] = 255;
        }
        return frame;
    }

    [Fact]
    public void StitchesDownwardScrollAndKeepsFixedFooterOnce()
    {
        var page = Page(1600);
        var session = new ScrollingCaptureSession(Width, View);
        var offsets = new[] { 0, 0, 37, 74, 74, 120, 181, 240, 300, 355, 410 };
        foreach (var offset in offsets) session.Accept(Frame(page, offset));
        var image = session.Compose(out var height);

        // 内容 = 页面 [0, 410 + View - Footer) 行，后面接一份工具栏。
        var contentRows = 410 + View - Footer;
        Assert.Equal(contentRows + Footer, height);
        Assert.Equal(page.AsSpan(0, contentRows * Width * 4).ToArray(), image.AsSpan(0, contentRows * Width * 4).ToArray());
        Assert.Equal(Frame(page, 410).AsSpan((View - Footer) * Width * 4).ToArray(), image.AsSpan(contentRows * Width * 4).ToArray());
        Assert.False(session.CoverageGap);
    }

    [Fact]
    public void FastScrollReportsGapAndRewindRecovers()
    {
        var page = Page(1600);
        var session = new ScrollingCaptureSession(Width, View);
        session.Accept(Frame(page, 0, footer: false));
        Assert.Equal(ScrollingStep.Kept, session.Accept(Frame(page, 60, footer: false)));
        // 一下滚过了一整屏：没有重叠，不能硬接。
        Assert.Equal(ScrollingStep.CoverageGap, session.Accept(Frame(page, 700, footer: false)));
        Assert.True(session.CoverageGap);
        Assert.Equal(View + 60, session.Height);
        // 往回滚到和上一段重叠的位置：断档消失，继续拼。
        var step = session.Accept(Frame(page, 140, footer: false));
        Assert.Contains(step, new[] { ScrollingStep.Kept, ScrollingStep.GapCleared });
        Assert.False(session.CoverageGap);
        session.Accept(Frame(page, 200, footer: false));
        var image = session.Compose(out var height);
        Assert.Equal(200 + View, height);
        Assert.Equal(page.AsSpan(0, height * Width * 4).ToArray(), image);
    }

    [Fact]
    public void IdenticalFramesDoNotGrowAndUpwardScrollIsIgnored()
    {
        var page = Page(1200);
        var session = new ScrollingCaptureSession(Width, View);
        session.Accept(Frame(page, 200, footer: false));
        Assert.Equal(ScrollingStep.Waiting, session.Accept(Frame(page, 200, footer: false)));
        Assert.Equal(ScrollingStep.Waiting, session.Accept(Frame(page, 150, footer: false)));
        Assert.Equal(View, session.Height);
        Assert.Equal(1, session.Strips);
        var (pixels, width, height) = session.Preview(80, 80);
        Assert.Equal(width * height * 4, pixels.Length);
        Assert.True(width <= 80 && height <= 80);
    }

    [Fact]
    public void AlignmentFindsExactShift()
    {
        var page = Page(900);
        var previous = ScrollingPixels.Registration(Frame(page, 100, footer: false), Width, View);
        var next = ScrollingPixels.Registration(Frame(page, 163, footer: false), Width, View);
        Assert.Equal(ScrollingAlignment.Down(63), ScrollingOverlap.Align(previous, next));
        Assert.Equal(ScrollingAlignment.Up(63), ScrollingOverlap.Align(next, previous));
        Assert.Equal(ScrollingAlignment.Identical, ScrollingOverlap.Align(previous, previous));
    }
}
