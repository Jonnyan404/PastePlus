using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class PinShadowTests
{
    [Theory]
    [InlineData(1.0, false)]
    [InlineData(1.5, false)]
    [InlineData(2.0, true)]
    public void RenderedTilesUsePremultipliedBgra8WithZeroInteriorAndOuterFade(double scale, bool elevated)
    {
        // 明显偏紫/蓝的强调色（Ink Accent #BB9AF7）
        const uint accent = 0xBB9AF7u;
        var slices = PinShadow.RenderSlices(accent, cornerRadiusDip: 12, scale: scale, elevated: elevated);

        PinShadowTile[] tiles =
        [
            slices.TopLeft, slices.Top, slices.TopRight,
            slices.Left, slices.Right,
            slices.BottomLeft, slices.Bottom, slices.BottomRight,
        ];

        var hasVisibleAccent = false;
        foreach (var tile in tiles)
        {
            Assert.True(tile.Width > 0 && tile.Height > 0);
            Assert.Equal(tile.Width * tile.Height * 4, tile.Pixels.Length);
            for (var offset = 0; offset < tile.Pixels.Length; offset += 4)
            {
                var b = tile.Pixels[offset];
                var g = tile.Pixels[offset + 1];
                var r = tile.Pixels[offset + 2];
                var a = tile.Pixels[offset + 3];
                Assert.True(b <= a && g <= a && r <= a, $"Non-premultiplied pixel BGRA=({b},{g},{r},{a})");
                if (a >= 20 && b > g) hasVisibleAccent = true;
            }
        }
        Assert.True(hasVisibleAccent, "Expected tinted shadow pixels carrying accent hue");

        // 内部像素（切片最靠中心的一角）严格为 A=0，避免透明圆角/透明 PNG 透出底色。
        Assert.Equal(0, AlphaAt(slices.TopLeft, slices.TopLeft.Width - 1, slices.TopLeft.Height - 1));
        Assert.Equal(0, AlphaAt(slices.Top, 0, slices.Top.Height - 1));
        Assert.Equal(0, AlphaAt(slices.TopRight, 0, slices.TopRight.Height - 1));
        Assert.Equal(0, AlphaAt(slices.Left, slices.Left.Width - 1, 0));
        Assert.Equal(0, AlphaAt(slices.Right, 0, 0));
        Assert.Equal(0, AlphaAt(slices.BottomLeft, slices.BottomLeft.Width - 1, 0));
        Assert.Equal(0, AlphaAt(slices.Bottom, 0, 0));
        Assert.Equal(0, AlphaAt(slices.BottomRight, 0, 0));

        // 最外圈衰减到 0，不会在 ShadowPad 边界出现硬裁切框。
        Assert.Equal(0, AlphaAt(slices.Top, 0, 0));
        Assert.Equal(0, AlphaAt(slices.Bottom, 0, slices.Bottom.Height - 1));
        Assert.Equal(0, AlphaAt(slices.Left, 0, 0));
        Assert.Equal(0, AlphaAt(slices.Right, slices.Right.Width - 1, 0));
    }

    [Fact]
    public void ElevatedShadowIsStrongerThanNormal()
    {
        var normal = PinShadow.RenderSlices(0x586FD6u, cornerRadiusDip: 0, scale: 1.0, elevated: false);
        var elevated = PinShadow.RenderSlices(0x586FD6u, cornerRadiusDip: 0, scale: 1.0, elevated: true);

        var normalPeak = PeakAlpha(normal.Bottom);
        var elevatedPeak = PeakAlpha(elevated.Bottom);
        Assert.True(normalPeak > 0);
        Assert.True(elevatedPeak > normalPeak, $"Expected elevated peak ({elevatedPeak}) > normal peak ({normalPeak})");
    }

    [Fact]
    public void ClampCornerRadiusHandlesInvalidAndSmallBounds()
    {
        Assert.Equal(0, PinShadow.ClampCornerRadius(-5, 100, 100));
        Assert.Equal(0, PinShadow.ClampCornerRadius(double.NaN, 100, 100));
        Assert.Equal(0, PinShadow.ClampCornerRadius(12, 0, 100));
        Assert.Equal(12, PinShadow.ClampCornerRadius(12, 100, 80));
        Assert.Equal(10, PinShadow.ClampCornerRadius(24, 20, 80));
    }

    private static byte AlphaAt(PinShadowTile tile, int x, int y) => tile.Pixels[(y * tile.Width + x) * 4 + 3];

    private static byte PeakAlpha(PinShadowTile tile)
    {
        byte peak = 0;
        for (var offset = 3; offset < tile.Pixels.Length; offset += 4)
            if (tile.Pixels[offset] > peak) peak = tile.Pixels[offset];
        return peak;
    }
}
