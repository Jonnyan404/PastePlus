using System.Buffers.Binary;

namespace PastePlus.Core.Recording;

/// <summary>
/// 整段录屏共用的自适应调色板（mac ScreenRecordFrameSpool.makeStablePalette）：
/// 在全部帧上均匀抽样约 50 万个像素做直方图，中位切分出 255 种颜色（第 256 个留作透明，帧间差分用）。
/// 同一种颜色在任何一帧里都映射到同一个下标，画面别处有动静时静止的部分不会闪（“水纹”）。
/// </summary>
public sealed class GifPalette
{
    public const int TransparentIndex = 255;
    private const int MaximumColors = 255;
    private const double TargetSamples = 500_000;

    private GifPalette(byte[] rgb, int count)
    {
        Rgb = rgb;
        Count = count;
    }

    /// <summary>256 × RGB 的全局颜色表；超出 <see cref="Count"/> 的位置为黑色。</summary>
    public byte[] Rgb { get; }

    /// <summary>有效颜色数（不含透明位）。</summary>
    public int Count { get; }

    /// <summary>逐帧喂入 BGRA 像素建直方图，最后 <see cref="Build"/>。</summary>
    public sealed class Builder(int width, int height, int frameCount)
    {
        private readonly Dictionary<int, long> _histogram = [];
        private readonly int _stride = Math.Max(1, (int)Math.Ceiling(Math.Sqrt((double)Math.Max(width, 800) * Math.Max(height, 450) * Math.Max(frameCount, 1) / TargetSamples)));
        private int _frame;

        public void Add(ReadOnlySpan<byte> bgra)
        {
            if (bgra.Length < width * height * 4) throw new ArgumentException("GIF 帧尺寸不匹配", nameof(bgra));
            // 与 mac 相同的抽样：行按帧错开，列再按行错开，避免总落在同一批像素上。
            for (var y = _frame % _stride; y < height; y += _stride)
            {
                var row = y * width * 4;
                for (var x = (_frame * 7 + y) % _stride; x < width; x += _stride)
                {
                    var offset = row + x * 4;
                    var key = bgra[offset + 2] << 16 | bgra[offset + 1] << 8 | bgra[offset];
                    _histogram[key] = _histogram.GetValueOrDefault(key) + 1;
                }
            }
            _frame++;
        }

        private readonly record struct Box(List<(int Key, long Count)> Items, int SplitChannel, double Score, long TotalCount);

        public GifPalette Build()
        {
            if (_histogram.Count == 0) _histogram[0] = 1;
            var boxes = new List<Box>(MaximumColors) { MakeBox(_histogram.Select(pair => (pair.Key, pair.Value)).ToList()) };
            while (boxes.Count < MaximumColors)
            {
                var candidate = -1;
                var best = double.MinValue;
                for (var index = 0; index < boxes.Count; index++)
                {
                    if (boxes[index].Items.Count < 2) continue;
                    var score = boxes[index].Score;
                    if (candidate < 0 || score > best) { candidate = index; best = score; }
                }
                if (candidate < 0) break;
                var chosen = boxes[candidate];
                boxes.RemoveAt(candidate);
                var box = chosen.Items;
                var channel = chosen.SplitChannel;
                box.Sort((left, right) =>
                {
                    var a = Channel(left.Key, channel);
                    var b = Channel(right.Key, channel);
                    return a == b ? left.Key.CompareTo(right.Key) : a.CompareTo(b);
                });
                var midpoint = Math.Max(1, chosen.TotalCount / 2);
                long cumulative = 0;
                var split = 1;
                for (var index = 0; index < box.Count - 1; index++)
                {
                    cumulative += box[index].Count;
                    split = index + 1;
                    if (cumulative >= midpoint) break;
                }
                boxes.Add(MakeBox(box.GetRange(0, split)));
                boxes.Add(MakeBox(box.GetRange(split, box.Count - split)));
            }

            var rgb = new byte[256 * 3];
            for (var index = 0; index < boxes.Count; index++)
            {
                long r = 0, g = 0, b = 0, count = 0;
                foreach (var (key, weight) in boxes[index].Items)
                {
                    r += (key >> 16 & 0xFF) * weight;
                    g += (key >> 8 & 0xFF) * weight;
                    b += (key & 0xFF) * weight;
                    count += weight;
                }
                count = Math.Max(1, count);
                rgb[index * 3] = (byte)(r / count);
                rgb[index * 3 + 1] = (byte)(g / count);
                rgb[index * 3 + 2] = (byte)(b / count);
            }
            return new GifPalette(rgb, boxes.Count);
        }

        private static int Channel(int key, int channel) => channel switch { 0 => key >> 16 & 0xFF, 1 => key >> 8 & 0xFF, _ => key & 0xFF };

        /// <summary>单遍统计盒子的最大范围通道与得分（最大通道范围 × 像素数的平方根）。</summary>
        private static Box MakeBox(List<(int Key, long Count)> items)
        {
            int lowR = 255, lowG = 255, lowB = 255;
            int highR = 0, highG = 0, highB = 0;
            long total = 0;
            foreach (var (key, count) in items)
            {
                var r = key >> 16 & 0xFF;
                var g = key >> 8 & 0xFF;
                var b = key & 0xFF;
                if (r < lowR) lowR = r;
                if (r > highR) highR = r;
                if (g < lowG) lowG = g;
                if (g > highG) highG = g;
                if (b < lowB) lowB = b;
                if (b > highB) highB = b;
                total += count;
            }
            var rangeR = highR - lowR;
            var rangeG = highG - lowG;
            var rangeB = highB - lowB;
            int channel, maxRange;
            if (rangeR >= rangeG && rangeR >= rangeB)
            {
                channel = 0;
                maxRange = rangeR;
            }
            else if (rangeG >= rangeB)
            {
                channel = 1;
                maxRange = rangeG;
            }
            else
            {
                channel = 2;
                maxRange = rangeB;
            }
            return new Box(items, channel, maxRange * Math.Sqrt(total), total);
        }
    }
}

/// <summary>
/// RGB → 调色板下标。整个 2^24 颜色空间用平铺表缓存（16 MiB 下标 + 2 MiB 标记，与 mac ColorMapper 相同），
/// 每个像素只做一次数组寻址；只在导出 GIF 时短暂存在。
/// </summary>
public sealed class GifColorMapper(GifPalette palette)
{
    private readonly byte[] _index = new byte[1 << 24];
    private readonly ulong[] _known = new ulong[(1 << 24) / 64];

    public GifPalette Palette { get; } = palette;

    public byte Map(int r, int g, int b)
    {
        r = Math.Clamp(r, 0, 255);
        g = Math.Clamp(g, 0, 255);
        b = Math.Clamp(b, 0, 255);
        var key = r << 16 | g << 8 | b;
        var word = key >> 6;
        var bit = 1UL << (key & 63);
        if ((_known[word] & bit) != 0) return _index[key];
        var nearest = Nearest(r, g, b);
        _index[key] = nearest;
        _known[word] |= bit;
        return nearest;
    }

    private byte Nearest(int r, int g, int b)
    {
        var rgb = Palette.Rgb;
        var best = 0;
        var bestDistance = int.MaxValue;
        for (var index = 0; index < Palette.Count; index++)
        {
            var dr = rgb[index * 3] - r;
            var dg = rgb[index * 3 + 1] - g;
            var db = rgb[index * 3 + 2] - b;
            // 人眼对绿最敏感、蓝最不敏感，加权后中性灰和肤色更稳。
            var distance = 2 * dr * dr + 4 * dg * dg + 3 * db * db;
            if (distance < bestDistance)
            {
                bestDistance = distance;
                best = index;
                if (distance == 0) break;
            }
        }
        return (byte)best;
    }
}

/// <summary>
/// 流式 GIF 编码：全局调色板 + 固定屏幕空间有序抖动（mac 同款，抖动图案不随画面移动）+ 真正的 LZW 压缩。
/// 与上一帧相比只写变化的矩形，矩形里没变的像素写成透明；完全没变的帧并入上一帧的时长。
/// 屏幕录像大多只有一小块在动，这样文件通常只有逐帧整图的几分之一。
/// </summary>
public sealed class GifEncoder : IDisposable
{
    /// <summary>8×8 Bayer 阈值矩阵（0–63）。</summary>
    private static readonly byte[] Bayer8 =
    [
        0, 32, 8, 40, 2, 34, 10, 42,
        48, 16, 56, 24, 50, 18, 58, 26,
        12, 44, 4, 36, 14, 46, 6, 38,
        60, 28, 52, 20, 62, 30, 54, 22,
        3, 35, 11, 43, 1, 33, 9, 41,
        51, 19, 59, 27, 49, 17, 57, 25,
        15, 47, 7, 39, 13, 45, 5, 37,
        63, 31, 55, 23, 61, 29, 53, 21,
    ];

    private readonly Stream _stream;
    private readonly int _width;
    private readonly int _height;
    private readonly GifColorMapper _mapper;
    private byte[]? _previous;
    private byte[] _current;
    private Pending? _pending;
    private bool _finished;

    private static readonly byte[] TransparentPixel = [GifPalette.TransparentIndex];

    private sealed record Pending(int X, int Y, int Width, int Height, byte[] Indices, bool Transparent, long Delay);

    public GifEncoder(Stream stream, int width, int height, GifColorMapper mapper)
    {
        if (width is < 1 or > 65535 || height is < 1 or > 65535) throw new ArgumentOutOfRangeException(nameof(width));
        _stream = stream;
        _width = width;
        _height = height;
        _mapper = mapper;
        _current = new byte[width * height];
        Span<byte> header = stackalloc byte[13];
        "GIF89a"u8.CopyTo(header);
        BinaryPrimitives.WriteUInt16LittleEndian(header[6..], (ushort)width);
        BinaryPrimitives.WriteUInt16LittleEndian(header[8..], (ushort)height);
        header[10] = 0xF7; // 有全局颜色表，8 位色深，256 色
        header[11] = 0;
        header[12] = 0;
        _stream.Write(header);
        _stream.Write(mapper.Palette.Rgb);
        // 无限循环（NETSCAPE2.0）。
        _stream.Write([0x21, 0xFF, 11, .. "NETSCAPE2.0"u8, 3, 1, 0, 0, 0]);
    }

    /// <summary>加入一帧（BGRA，自上而下）；<paramref name="delayCentiseconds"/> 是这一帧显示的时长（1/100 秒）。</summary>
    public void AddFrame(ReadOnlySpan<byte> bgra, int delayCentiseconds)
    {
        ObjectDisposedException.ThrowIf(_finished, this);
        if (bgra.Length < _width * _height * 4) throw new ArgumentException("GIF 帧尺寸不匹配", nameof(bgra));
        Quantize(bgra, _current);
        var delay = Math.Max(1L, delayCentiseconds);
        if (_previous is null)
        {
            _pending = new(0, 0, _width, _height, (byte[])_current.Clone(), false, delay);
        }
        else if (ChangedBounds(_previous, _current) is not { } bounds)
        {
            // 画面没变：延长上一帧，不写新帧（Flush 时按 65535 cs 上限拆段）。
            _pending = _pending! with { Delay = _pending.Delay + delay };
        }
        else
        {
            Flush();
            var (x, y, w, h) = bounds;
            var indices = new byte[w * h];
            for (var row = 0; row < h; row++)
            {
                var source = (y + row) * _width + x;
                for (var column = 0; column < w; column++)
                {
                    var value = _current[source + column];
                    indices[row * w + column] = value == _previous[source + column] ? (byte)GifPalette.TransparentIndex : value;
                }
            }
            _pending = new(x, y, w, h, indices, true, delay);
        }
        (_previous, _current) = (_current, _previous ?? new byte[_width * _height]);
    }

    private void Quantize(ReadOnlySpan<byte> bgra, byte[] output)
    {
        for (var y = 0; y < _height; y++)
        {
            var row = y * _width;
            var dither = (y & 7) * 8;
            for (var x = 0; x < _width; x++)
            {
                var offset = (row + x) * 4;
                // 固定的屏幕空间抖动（-3…+3），平滑调色板的色阶又不会随画面移动。
                var bias = Bayer8[dither + (x & 7)] * 7 / 64 - 3;
                output[row + x] = _mapper.Map(Clamp(bgra[offset + 2] + bias), Clamp(bgra[offset + 1] + bias), Clamp(bgra[offset] + bias));
            }
        }
    }

    private static int Clamp(int value) => value < 0 ? 0 : value > 255 ? 255 : value;

    private (int X, int Y, int Width, int Height)? ChangedBounds(byte[] previous, byte[] current)
    {
        int top = -1, bottom = -1, left = _width, right = -1;
        for (var y = 0; y < _height; y++)
        {
            var row = previous.AsSpan(y * _width, _width);
            var next = current.AsSpan(y * _width, _width);
            var first = row.CommonPrefixLength(next);
            if (first == _width) continue;
            var last = _width - 1;
            while (last > first && row[last] == next[last]) last--;
            if (top < 0) top = y;
            bottom = y;
            left = Math.Min(left, first);
            right = Math.Max(right, last);
        }
        return top < 0 ? null : (left, top, right - left + 1, bottom - top + 1);
    }

    private void Flush()
    {
        if (_pending is not { } frame) return;
        _pending = null;
        var firstDelay = (int)Math.Min(65535L, frame.Delay);
        WriteImage(frame.X, frame.Y, frame.Width, frame.Height, frame.Indices, frame.Transparent, firstDelay);
        var remaining = frame.Delay - firstDelay;
        while (remaining > 0)
        {
            var chunk = (int)Math.Min(65535L, remaining);
            WriteImage(0, 0, 1, 1, TransparentPixel, transparent: true, chunk);
            remaining -= chunk;
        }
    }

    private void WriteImage(int x, int y, int width, int height, byte[] indices, bool transparent, int delay)
    {
        Span<byte> control = [0x21, 0xF9, 4, (byte)(transparent ? 0b0000_0101 : 0b0000_0100), 0, 0, (byte)GifPalette.TransparentIndex, 0];
        // 处置方式 1（保留）：下一帧画在这一帧之上，透明像素露出之前的画面。
        BinaryPrimitives.WriteUInt16LittleEndian(control[4..], (ushort)delay);
        _stream.Write(control);
        Span<byte> descriptor = stackalloc byte[10];
        descriptor[0] = 0x2C;
        BinaryPrimitives.WriteUInt16LittleEndian(descriptor[1..], (ushort)x);
        BinaryPrimitives.WriteUInt16LittleEndian(descriptor[3..], (ushort)y);
        BinaryPrimitives.WriteUInt16LittleEndian(descriptor[5..], (ushort)width);
        BinaryPrimitives.WriteUInt16LittleEndian(descriptor[7..], (ushort)height);
        descriptor[9] = 0;
        _stream.Write(descriptor);
        GifLzw.Write(_stream, indices);
    }

    /// <summary>写出最后一帧和文件尾。</summary>
    public void Finish()
    {
        if (_finished) return;
        _finished = true;
        Flush();
        _stream.WriteByte(0x3B);
        _stream.Flush();
    }

    public void Dispose() => Finish();
}

/// <summary>GIF 的变长 LZW（最小码长 8，码长最多 12 位，字典满了发清除码重来）。</summary>
public static class GifLzw
{
    private const int MaxBits = 12;
    private const int MaxCode = 1 << MaxBits;
    // 素数大小的开放寻址散列表（经典 compress 的做法），装填率约 80%。
    private const int TableSize = 5003;

    public static void Write(Stream stream, ReadOnlySpan<byte> indices)
    {
        const int minimumCodeSize = 8;
        const int clear = 1 << minimumCodeSize;
        const int end = clear + 1;
        stream.WriteByte(minimumCodeSize);
        var output = new BlockWriter(stream);
        var keys = new int[TableSize];
        var codes = new int[TableSize];
        Array.Fill(keys, -1);
        var codeSize = minimumCodeSize + 1;
        var nextCode = end + 1;
        output.Write(clear, codeSize);
        if (indices.Length == 0)
        {
            output.Write(end, codeSize);
            output.Finish();
            return;
        }
        var prefix = (int)indices[0];
        for (var position = 1; position < indices.Length; position++)
        {
            int symbol = indices[position];
            var key = symbol << MaxBits | prefix;
            var slot = (symbol << 4 ^ prefix) % TableSize;
            var step = slot == 0 ? 1 : TableSize - slot;
            var found = -1;
            while (keys[slot] >= 0)
            {
                if (keys[slot] == key) { found = codes[slot]; break; }
                slot -= step;
                if (slot < 0) slot += TableSize;
            }
            if (found >= 0)
            {
                prefix = found;
                continue;
            }
            output.Write(prefix, codeSize);
            prefix = symbol;
            if (nextCode < MaxCode)
            {
                // 解码器在读到这个码之后才把新串加进字典，码长在 nextCode 超过当前上限时加一。
                if (nextCode >= 1 << codeSize) codeSize++;
                keys[slot] = key;
                codes[slot] = nextCode++;
            }
            else
            {
                output.Write(clear, codeSize);
                Array.Fill(keys, -1);
                codeSize = minimumCodeSize + 1;
                nextCode = end + 1;
            }
        }
        output.Write(prefix, codeSize);
        // 解码器读完最后一个数据码也会加一条字典项，结束码按它此时的码长写。
        if (nextCode >= 1 << codeSize && codeSize < MaxBits) codeSize++;
        output.Write(end, codeSize);
        output.Finish();
    }

    /// <summary>把码按位打包，再切成最多 255 字节一块的数据子块。</summary>
    private ref struct BlockWriter(Stream stream)
    {
        private readonly Stream _stream = stream;
        private readonly byte[] _block = new byte[256];
        private int _length;
        private int _accumulator;
        private int _bits;

        public void Write(int code, int size)
        {
            _accumulator |= code << _bits;
            _bits += size;
            while (_bits >= 8)
            {
                Push((byte)_accumulator);
                _accumulator >>= 8;
                _bits -= 8;
            }
        }

        private void Push(byte value)
        {
            _block[++_length] = value;
            if (_length == 255) Emit();
        }

        private void Emit()
        {
            if (_length == 0) return;
            _block[0] = (byte)_length;
            _stream.Write(_block, 0, _length + 1);
            _length = 0;
        }

        public void Finish()
        {
            if (_bits > 0) Push((byte)_accumulator);
            _bits = 0;
            Emit();
            _stream.WriteByte(0); // 块结束
        }
    }
}
