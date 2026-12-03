using System.Globalization;

namespace PastePlus.Core.Presentation;

/// <summary>输出长度使用屏幕有效像素，导出时按当前显示器缩放。</summary>
public sealed record ScreenshotOutput(double Radius = 0, int Padding = 24, bool Shadow = false, uint Background = 0)
{
    public (byte[] Pixels, int Width, int Height) Apply(byte[] source, int width, int height, double scale)
    {
        if (width < 1 || height < 1 || source.Length != checked(width * height * 4)) throw new ArgumentException("截图像素尺寸不匹配");
        if (scale <= 0 || !double.IsFinite(scale)) throw new ArgumentOutOfRangeException(nameof(scale), "缩放比例必须大于 0");
        var padding = (int)Math.Round(Math.Clamp(Padding, 0, 120) * scale);
        var outputWidth = checked(width + padding * 2);
        var outputHeight = checked(height + padding * 2);
        if ((long)outputWidth * outputHeight > 80_000_000) throw new InvalidOperationException(L("截图过大，请减小选区或边距", "Screenshot is too large. Reduce the selection or padding."));
        var pixels = new byte[checked(outputWidth * outputHeight * 4)];
        var radius = Math.Min(Math.Clamp(Radius, 0, 200) * scale, Math.Min(width, height) / 2.0);
        var backgroundAlpha = (byte)(Background >> 24);
        var cornerBand = (int)Math.Ceiling(radius);
        var halfWidth = width / 2.0;
        var halfHeight = height / 2.0;
        var shadowOffset = 4 * scale;
        var shadowSigma = 9 * scale;
        var twoSigmaSq = 2 * shadowSigma * shadowSigma;

        for (var row = 0; row < outputHeight; row++)
        {
            var srcY = row - padding;
            var insideY = (uint)srcY < (uint)height;
            if (!insideY)
            {
                for (var column = 0; column < outputWidth; column++)
                    BlendPixel(source, width, height, padding, scale, radius, backgroundAlpha, halfWidth, halfHeight, shadowOffset, twoSigmaSq, pixels, outputWidth, row, column);
                continue;
            }

            var inSideBand = srcY >= cornerBand && srcY < height - cornerBand;
            var safeLeft = inSideBand ? 0 : Math.Min(cornerBand, width);
            var safeRight = inSideBand ? width : Math.Max(safeLeft, width - cornerBand);

            var leftStop = padding + safeLeft;
            for (var column = 0; column < leftStop; column++)
                BlendPixel(source, width, height, padding, scale, radius, backgroundAlpha, halfWidth, halfHeight, shadowOffset, twoSigmaSq, pixels, outputWidth, row, column);

            var srcRowBase = srcY * width * 4;
            var dstRowBase = row * outputWidth * 4;
            for (var srcX = safeLeft; srcX < safeRight; srcX++)
            {
                var srcOff = srcRowBase + srcX * 4;
                var dstOff = dstRowBase + (padding + srcX) * 4;
                if (source[srcOff + 3] == 255)
                {
                    pixels[dstOff] = source[srcOff];
                    pixels[dstOff + 1] = source[srcOff + 1];
                    pixels[dstOff + 2] = source[srcOff + 2];
                    pixels[dstOff + 3] = 255;
                }
                else
                {
                    BlendPixel(source, width, height, padding, scale, radius, backgroundAlpha, halfWidth, halfHeight, shadowOffset, twoSigmaSq, pixels, outputWidth, row, padding + srcX);
                }
            }

            for (var column = padding + safeRight; column < outputWidth; column++)
                BlendPixel(source, width, height, padding, scale, radius, backgroundAlpha, halfWidth, halfHeight, shadowOffset, twoSigmaSq, pixels, outputWidth, row, column);
        }
        return (pixels, outputWidth, outputHeight);
    }

    private void BlendPixel(byte[] source, int width, int height, int padding, double scale, double radius, byte backgroundAlpha,
        double halfWidth, double halfHeight, double shadowOffset, double twoSigmaSq, byte[] pixels, int outputWidth, int row, int column)
    {
        var offset = (row * outputWidth + column) * 4;
        var localX = column - padding + 0.5;
        var localY = row - padding + 0.5;
        var distanceX = Math.Abs(localX - halfWidth) - halfWidth + radius;
        var distanceY = Math.Abs(localY - halfHeight) - halfHeight + radius;
        var dx = Math.Max(0, distanceX);
        var dy = Math.Max(0, distanceY);
        var distance = Math.Sqrt(dx * dx + dy * dy) + Math.Min(0, Math.Max(distanceX, distanceY)) - radius;
        var coverage = Math.Clamp(0.5 - distance, 0, 1);
        var shadowEdge = Math.Max(0, distance - shadowOffset);
        var shadow = Shadow ? 0.28 * Math.Exp(-(shadowEdge * shadowEdge) / twoSigmaSq) : 0;
        var underAlpha = shadow + backgroundAlpha / 255.0 * (1 - shadow);
        var sourceOffset = (Math.Clamp(row - padding, 0, height - 1) * width + Math.Clamp(column - padding, 0, width - 1)) * 4;
        var alpha = source[sourceOffset + 3] / 255.0 * coverage;
        var outputAlpha = alpha + underAlpha * (1 - alpha);
        for (var channel = 0; channel < 3; channel++)
        {
            var backdrop = (byte)(Background >> (channel * 8)) * backgroundAlpha / 255.0 * (1 - shadow);
            pixels[offset + channel] = outputAlpha == 0 ? (byte)0 : (byte)Math.Clamp(Math.Round((source[sourceOffset + channel] * alpha + backdrop * (1 - alpha)) / outputAlpha), 0, 255);
        }
        pixels[offset + 3] = (byte)Math.Round(outputAlpha * 255);
    }
}

public static class PickedColor
{
    public static string Format(byte red, byte green, byte blue, int format)
    {
        if (format == 0) return $"#{red:X2}{green:X2}{blue:X2}";
        if (format == 1) return $"rgb({red}, {green}, {blue})";
        var channels = new[] { red / 255.0, green / 255.0, blue / 255.0 };
        var max = channels.Max();
        var min = channels.Min();
        var lightness = (max + min) / 2;
        var delta = max - min;
        var saturation = delta == 0 ? 0 : delta / (1 - Math.Abs(2 * lightness - 1));
        var hue = delta == 0 ? 0 : max == channels[0] ? ((channels[1] - channels[2]) / delta + 6) % 6 : max == channels[1] ? (channels[2] - channels[0]) / delta + 2 : (channels[0] - channels[1]) / delta + 4;
        return string.Create(CultureInfo.InvariantCulture, $"hsl({Math.Round(hue * 60)}, {Math.Round(saturation * 100)}%, {Math.Round(lightness * 100)}%)");
    }
}
