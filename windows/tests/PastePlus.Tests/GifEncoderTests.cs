using System.Buffers.Binary;
using PastePlus.Core.Recording;

namespace PastePlus.Tests;

public sealed class GifEncoderTests
{
    [Fact]
    public void LzwRoundTripsAcrossDictionaryResets()
    {
        // 足够长、足够杂，字典会写满 4096 项并多次清除重来；再混一段长串重复，覆盖长前缀。
        var random = new Random(7);
        var data = new byte[200_000];
        for (var index = 0; index < data.Length; index++) data[index] = index % 5000 < 3000 ? (byte)random.Next(256) : (byte)(index / 97 % 4);
        using var stream = new MemoryStream();
        GifLzw.Write(stream, data);
        var decoded = DecodeLzw(stream.ToArray(), 0, out _);
        Assert.Equal(data, decoded);
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(254)]
    [InlineData(255)]
    [InlineData(256)]
    [InlineData(4100)]
    public void LzwHandlesCodeWidthBoundaries(int length)
    {
        // 长度落在码长切换点附近时，结束码的码长也要和解码器一致。
        var data = Enumerable.Range(0, length).Select(index => (byte)(index * 31 % 251)).ToArray();
        using var stream = new MemoryStream();
        GifLzw.Write(stream, data);
        Assert.Equal(data, DecodeLzw(stream.ToArray(), 0, out _));
    }

    [Fact]
    public void EncodesChangedRegionsAndMergesStillFrames()
    {
        const int width = 64, height = 40;
        var red = Solid(width, height, 230, 40, 40);
        var withSquare = (byte[])red.Clone();
        for (var y = 10; y < 20; y++)
        for (var x = 30; x < 45; x++)
        {
            var offset = (y * width + x) * 4;
            withSquare[offset] = 220; withSquare[offset + 1] = 90; withSquare[offset + 2] = 20; // BGRA：蓝色方块
        }

        var builder = new GifPalette.Builder(width, height, 3);
        builder.Add(red);
        builder.Add(withSquare);
        builder.Add(withSquare);
        var palette = builder.Build();
        using var stream = new MemoryStream();
        using (var encoder = new GifEncoder(stream, width, height, new GifColorMapper(palette)))
        {
            encoder.AddFrame(red, 10);
            encoder.AddFrame(withSquare, 10);
            encoder.AddFrame(withSquare, 25); // 没变：并入上一帧
        }

        var frames = Decode(stream.ToArray());
        Assert.Equal(2, frames.Count);
        Assert.Equal(10, frames[0].Delay);
        Assert.Equal(35, frames[1].Delay);
        // 第二帧只写了变化的矩形。
        Assert.Equal((30, 10, 15, 10), frames[1].Rect);
        AssertClose(red, frames[0].Canvas, 6);
        AssertClose(withSquare, frames[1].Canvas, 6);
    }

    [Fact]
    public void PaletteKeepsGradientsCloseWithStableMapping()
    {
        const int width = 256, height = 64;
        var gradient = new byte[width * height * 4];
        for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
        {
            var offset = (y * width + x) * 4;
            gradient[offset] = (byte)(255 - x); gradient[offset + 1] = (byte)(y * 4); gradient[offset + 2] = (byte)x; gradient[offset + 3] = 255;
        }
        var builder = new GifPalette.Builder(width, height, 1);
        builder.Add(gradient);
        var palette = builder.Build();
        Assert.InRange(palette.Count, 200, 255);

        using var stream = new MemoryStream();
        using (var encoder = new GifEncoder(stream, width, height, new GifColorMapper(palette))) encoder.AddFrame(gradient, 5);
        var frame = Assert.Single(Decode(stream.ToArray()));
        AssertClose(gradient, frame.Canvas, 24);
        // 同一种颜色总映射到同一个下标：与位置无关的稳定映射（抖动只取决于像素坐标）。
        var mapper = new GifColorMapper(palette);
        Assert.Equal(mapper.Map(10, 20, 30), mapper.Map(10, 20, 30));
    }

    private static byte[] Solid(int width, int height, byte r, byte g, byte b)
    {
        var pixels = new byte[width * height * 4];
        for (var offset = 0; offset < pixels.Length; offset += 4) { pixels[offset] = b; pixels[offset + 1] = g; pixels[offset + 2] = r; pixels[offset + 3] = 255; }
        return pixels;
    }

    private static void AssertClose(byte[] expectedBgra, byte[] actualRgb, int tolerance)
    {
        var worst = 0;
        for (var pixel = 0; pixel < expectedBgra.Length / 4; pixel++)
        {
            worst = Math.Max(worst, Math.Abs(expectedBgra[pixel * 4 + 2] - actualRgb[pixel * 3]));
            worst = Math.Max(worst, Math.Abs(expectedBgra[pixel * 4 + 1] - actualRgb[pixel * 3 + 1]));
            worst = Math.Max(worst, Math.Abs(expectedBgra[pixel * 4] - actualRgb[pixel * 3 + 2]));
        }
        Assert.True(worst <= tolerance, $"最大误差 {worst} 超过 {tolerance}");
    }

    private sealed record DecodedFrame(int Delay, (int X, int Y, int Width, int Height) Rect, byte[] Canvas);

    /// <summary>测试用的最小 GIF 解码器：全局颜色表、图形控制扩展（透明、时长）、处置方式 1。</summary>
    private static List<DecodedFrame> Decode(byte[] gif)
    {
        Assert.Equal("GIF89a"u8.ToArray(), gif[..6]);
        var width = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(6));
        var height = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(8));
        Assert.Equal(0xF7, gif[10]);
        var table = gif.AsSpan(13, 768).ToArray();
        var canvas = new byte[width * height * 3];
        var frames = new List<DecodedFrame>();
        var position = 13 + 768;
        int delay = 0, transparent = -1;
        while (true)
        {
            var marker = gif[position++];
            if (marker == 0x3B) break;
            if (marker == 0x21)
            {
                var label = gif[position++];
                if (label == 0xF9)
                {
                    var flags = gif[position + 1];
                    delay = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position + 2));
                    transparent = (flags & 1) != 0 ? gif[position + 4] : -1;
                }
                while (gif[position] != 0) position += gif[position] + 1;
                position++;
                continue;
            }
            Assert.Equal(0x2C, marker);
            var x = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position));
            var y = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position + 2));
            var w = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position + 4));
            var h = BinaryPrimitives.ReadUInt16LittleEndian(gif.AsSpan(position + 6));
            position += 9;
            var indices = DecodeLzw(gif, position, out var consumed);
            position += consumed;
            Assert.Equal(w * h, indices.Length);
            for (var row = 0; row < h; row++)
            for (var column = 0; column < w; column++)
            {
                var index = indices[row * w + column];
                if (index == transparent) continue;
                var target = ((y + row) * width + x + column) * 3;
                canvas[target] = table[index * 3]; canvas[target + 1] = table[index * 3 + 1]; canvas[target + 2] = table[index * 3 + 2];
            }
            frames.Add(new(delay, (x, y, w, h), (byte[])canvas.Clone()));
        }
        return frames;
    }

    /// <summary>从 <paramref name="start"/>（最小码长那个字节）开始解一段 LZW 图像数据。</summary>
    private static byte[] DecodeLzw(byte[] data, int start, out int consumed)
    {
        var minimum = data[start];
        var position = start + 1;
        var bytes = new List<byte>();
        while (data[position] != 0)
        {
            var length = data[position];
            bytes.AddRange(data.AsSpan(position + 1, length).ToArray());
            position += length + 1;
        }
        consumed = position + 1 - start;
        var clear = 1 << minimum;
        var end = clear + 1;
        var size = minimum + 1;
        var dictionary = new List<byte[]>();
        void Reset()
        {
            dictionary.Clear();
            for (var code = 0; code < clear; code++) dictionary.Add([(byte)code]);
            dictionary.Add([]);
            dictionary.Add([]);
            size = minimum + 1;
        }
        Reset();
        var output = new List<byte>();
        var bitPosition = 0;
        byte[]? previous = null;
        while (true)
        {
            var code = 0;
            for (var bit = 0; bit < size; bit++, bitPosition++)
                if ((bytes[bitPosition >> 3] >> (bitPosition & 7) & 1) != 0) code |= 1 << bit;
            if (code == clear) { Reset(); previous = null; continue; }
            if (code == end) break;
            byte[] entry;
            if (code < dictionary.Count) entry = dictionary[code];
            else if (code == dictionary.Count && previous is not null) entry = [.. previous, previous[0]];
            else throw new InvalidDataException($"非法 LZW 码 {code}");
            output.AddRange(entry);
            if (previous is not null && dictionary.Count < 4096) dictionary.Add([.. previous, entry[0]]);
            previous = entry;
            if (dictionary.Count == 1 << size && size < 12) size++;
        }
        return [.. output];
    }
}
