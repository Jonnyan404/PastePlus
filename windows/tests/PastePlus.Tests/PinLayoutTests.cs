using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class PinLayoutTests
{
    [Theory]
    [InlineData(1920, 1080, 1)]
    [InlineData(1968, 1128, 1)]
    [InlineData(1980, 1140, 1.25)]
    [InlineData(1992, 1152, 1.5)]
    [InlineData(2016, 1176, 2)]
    [InlineData(300, 200, 1.25)]
    public void ImagePinsKeepNativePixelsEvenWhenLargerThanWorkArea(int width, int height, double scale)
    {
        var workHeight = 1080 - (int)(48 * scale);
        Assert.Equal(1, PinLayout.InitialZoom(width, height, 1920, workHeight, scale, originalSize: true));
    }

    [Theory]
    [InlineData(1920, 1080, 1920, 1032, 1, 520.0 / 1920)]
    [InlineData(1920, 1080, 1920, 1020, 1.25, 650.0 / 1920)]
    [InlineData(400, 1000, 1920, 1032, 1, 0.72)]
    [InlineData(400, 1000, 1920, 600, 1, 0.6)]
    [InlineData(300, 200, 1920, 1032, 1, 1)]
    public void TextCardPinsStillFitPreviewLimitsAndWorkArea(int width, int height, int workWidth, int workHeight, double scale, double expected)
    {
        Assert.Equal(expected, PinLayout.InitialZoom(width, height, workWidth, workHeight, scale, originalSize: false), 10);
    }
}
