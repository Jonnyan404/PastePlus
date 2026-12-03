using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class ScreenshotOutputTests
{
    [Theory]
    [InlineData(1)]
    [InlineData(1.25)]
    [InlineData(1.5)]
    [InlineData(2)]
    public void DefaultPaddingPreservesEveryScreenshotPixel(double scale)
    {
        const int width = 1920, height = 1080;
        var source = new byte[width * height * 4];
        for (var offset = 0; offset < source.Length; offset += 4)
        {
            var pixel = offset / 4;
            source[offset] = (byte)(pixel % width % 256);
            source[offset + 1] = (byte)(pixel / width % 256);
            source[offset + 2] = (byte)(pixel % 2 == 0 ? 0 : 255);
            source[offset + 3] = 255;
        }
        var padding = (int)Math.Round(24 * scale);
        var output = new ScreenshotOutput().Apply(source, width, height, scale);
        Assert.Equal(width + padding * 2, output.Width);
        Assert.Equal(height + padding * 2, output.Height);
        for (var row = 0; row < height; row++)
            Assert.True(source.AsSpan(row * width * 4, width * 4).SequenceEqual(
                output.Pixels.AsSpan(((row + padding) * output.Width + padding) * 4, width * 4)), $"Screenshot row {row} changed");
    }

    [Fact]
    public void PaddingRadiusAndTransparentPixelsArePreserved()
    {
        var source = Enumerable.Repeat((byte)255, 16 * 16 * 4).ToArray();
        var output = new ScreenshotOutput(8, 4).Apply(source, 16, 16, 1);
        Assert.Equal(24, output.Width);
        Assert.Equal(24, output.Height);
        Assert.Equal(0, output.Pixels[3]);
        Assert.Equal(255, output.Pixels[(12 * 24 + 12) * 4 + 3]);
        Assert.Equal(0, output.Pixels[(4 * 24 + 4) * 4 + 3]);
        Assert.Equal("#FF0000", PickedColor.Format(255, 0, 0, 0));
        Assert.Equal("rgb(0, 128, 255)", PickedColor.Format(0, 128, 255, 1));
        Assert.Equal("hsl(0, 100%, 50%)", PickedColor.Format(255, 0, 0, 2));
        Assert.Equal("hsl(0, 0%, 0%)", PickedColor.Format(0, 0, 0, 2));
    }

    [Fact]
    public void PinModeKeepsExactCropDimensionsWithTransparentRoundedCorners()
    {
        const int width = 40, height = 30;
        var source = new byte[width * height * 4];
        for (var offset = 0; offset < source.Length; offset += 4)
        {
            source[offset] = 40;
            source[offset + 1] = 120;
            source[offset + 2] = 220;
            source[offset + 3] = 255;
        }
        var output = new ScreenshotOutput(Radius: 10, Padding: 0, Shadow: false, Background: 0).Apply(source, width, height, scale: 1);
        Assert.Equal(width, output.Width);
        Assert.Equal(height, output.Height);
        // 四个外角因圆角裁切而完全透明，中心保持不透明原色。
        Assert.Equal(0, output.Pixels[3]);
        Assert.Equal(0, output.Pixels[(width - 1) * 4 + 3]);
        Assert.Equal(0, output.Pixels[((height - 1) * width) * 4 + 3]);
        Assert.Equal(0, output.Pixels[((height - 1) * width + (width - 1)) * 4 + 3]);
        var center = ((height / 2) * width + (width / 2)) * 4;
        Assert.Equal(40, output.Pixels[center]);
        Assert.Equal(120, output.Pixels[center + 1]);
        Assert.Equal(220, output.Pixels[center + 2]);
        Assert.Equal(255, output.Pixels[center + 3]);
    }
}
