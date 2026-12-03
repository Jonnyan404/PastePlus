using PastePlus.Core.Models;
using PastePlus.Core.Records;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

public class RecordFactoryTests
{
    private static readonly DateTimeOffset Now = new(2026, 11, 2, 8, 0, 0, TimeSpan.Zero);

    [Fact]
    public void TextIsTrimmedAndClassified()
    {
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Text("  看看 https://example.com  \n"), ClipboardHistoryLimits.Default, Now);

        Assert.Equal(ClipboardKind.Link, record.Kind);
        Assert.Equal("看看 https://example.com", record.Text);
        Assert.Equal("https://example.com", record.UrlString);
        Assert.Equal(Now, record.CreatedAt);
    }

    [Fact]
    public void BlankTextIsRejected()
    {
        Assert.Throws<ClipboardRejectedException>(() =>
            ClipboardRecordFactory.Create(new ClipboardPayload.Text(" \n\t "), ClipboardHistoryLimits.Default, Now));
    }

    [Fact]
    public void ImageUsesHashAsFileName()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var png = TestData.Png(100, 50);
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Image(png), ClipboardHistoryLimits.Default, Now);

        Assert.Equal(ClipboardKind.Image, record.Kind);
        Assert.EndsWith(".png", record.ContentHash);
        Assert.Equal(record.ContentHash, record.ImagePath);
        Assert.StartsWith("图片 ", record.Preview);
    }

    [Fact]
    public void ImageOverPixelBudgetIsRejected()
    {
        var limits = ClipboardHistoryLimits.Default with { MaximumImagePixels = 1_000_000 };
        Assert.Throws<ClipboardRejectedException>(() =>
            ClipboardRecordFactory.Create(new ClipboardPayload.Image(TestData.Png(2000, 1000)), limits, Now));
    }

    [Fact]
    public void InvalidImageIsRejected()
    {
        Assert.Throws<ClipboardRejectedException>(() =>
            ClipboardRecordFactory.Create(new ClipboardPayload.Image([1, 2, 3]), ClipboardHistoryLimits.Default, Now));
    }

    [Theory]
    [InlineData(999, "999 字节")]
    [InlineData(345_678, "346 KB")]
    [InlineData(1_234_567, "1.2 MB")]
    public void FormatsBytesLikeMacOS(long bytes, string expected)
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal(expected, ClipboardRecordFactory.FormatBytes(bytes));
    }

    [Fact]
    public void DibGetsBitmapFileHeader()
    {
        // 2x1 的 32 位 BITMAPINFOHEADER，像素紧跟在 40 字节头后面。
        var dib = new byte[40 + 8];
        BitConverter.GetBytes(40).CopyTo(dib, 0);
        BitConverter.GetBytes(2).CopyTo(dib, 4);
        BitConverter.GetBytes(1).CopyTo(dib, 8);
        BitConverter.GetBytes((ushort)1).CopyTo(dib, 12);
        BitConverter.GetBytes((ushort)32).CopyTo(dib, 14);

        var bmp = DibConverter.ToBmpFile(dib)!;

        Assert.Equal((byte)'B', bmp[0]);
        Assert.Equal((byte)'M', bmp[1]);
        Assert.Equal(bmp.Length, BitConverter.ToInt32(bmp, 2));
        Assert.Equal(14 + 40, BitConverter.ToInt32(bmp, 10));
    }

    [Theory]
    [InlineData(0x40000001)] // ×4 在 int 里溢出成 4，看起来像一个合法的颜色表
    [InlineData(-1)]
    public void DibWithBogusColorTableIsRejected(int colorsUsed)
    {
        var dib = new byte[40 + 8];
        BitConverter.GetBytes(40).CopyTo(dib, 0);
        BitConverter.GetBytes(2).CopyTo(dib, 4);
        BitConverter.GetBytes(1).CopyTo(dib, 8);
        BitConverter.GetBytes((ushort)1).CopyTo(dib, 12);
        BitConverter.GetBytes((ushort)32).CopyTo(dib, 14);
        BitConverter.GetBytes(colorsUsed).CopyTo(dib, 32);

        Assert.Null(DibConverter.ToBmpFile(dib));
    }
}
