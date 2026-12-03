using System.IO.Compression;

namespace PastePlus.Core.Recording;

/// <summary>
/// GIF 录制时的临时帧：每帧 BGRA 像素用最快档 zlib 压缩（屏幕画面通常能压到十分之一），全部追加进同一个文件，记下每帧的位置和采集时刻。
/// </summary>
/// <remarks>
/// <para>只用一个文件：以前每帧新建一个文件，Windows 上每次创建、关闭都有开销，杀毒软件还会逐个扫描新文件，CI 上单帧偶尔要 200 ms，帧率被拖慢。</para>
/// <para>录制线程 <see cref="Append"/>，录完 <see cref="Complete"/> 关闭文件；之后导出（可以失败重试多次）各自 <see cref="OpenReader"/> 读取。
/// 文件不再被占用，删除临时文件夹不会失败。</para>
/// </remarks>
public sealed class GifFrameSpool : IDisposable
{
    private readonly List<(long Offset, int Length, double Time)> _frames = [];
    private FileStream? _writer;

    private GifFrameSpool(string path, int frameBytes)
    {
        Path = path;
        FrameBytes = frameBytes;
    }

    /// <summary>新建临时帧文件（不能已存在）。</summary>
    /// <param name="frameBytes">一帧像素的字节数（宽 × 高 × 4）。</param>
    public static GifFrameSpool Create(string path, int frameBytes)
    {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(frameBytes);
        var spool = new GifFrameSpool(path, frameBytes);
        spool._writer = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read, 1 << 16);
        return spool;
    }

    public string Path { get; }

    public int FrameBytes { get; }

    public int Count => _frames.Count;

    /// <summary>第 <paramref name="index"/> 帧的采集时刻（秒）。</summary>
    public double TimeAt(int index) => _frames[index].Time;

    /// <summary>压缩并追加一帧。只在录制线程上调用。</summary>
    public void Append(ReadOnlySpan<byte> pixels, double time)
    {
        var writer = _writer ?? throw new InvalidOperationException("GIF 临时帧已经写完，不能再追加");
        if (pixels.Length != FrameBytes) throw new ArgumentException($"一帧应为 {FrameBytes} 字节，实际 {pixels.Length}", nameof(pixels));
        var offset = writer.Position;
        using (var zlib = new ZLibStream(writer, CompressionLevel.Fastest, leaveOpen: true)) zlib.Write(pixels);
        _frames.Add((offset, checked((int)(writer.Position - offset)), time));
    }

    /// <summary>录制结束：写完并关闭文件。可以重复调用。</summary>
    public void Complete()
    {
        _writer?.Dispose();
        _writer = null;
    }

    public void Dispose() => Complete();

    /// <summary>打开一个读取器（录制结束后才能读）。</summary>
    public Reader OpenReader()
    {
        if (_writer is not null) throw new InvalidOperationException("GIF 临时帧还在写入");
        return new Reader(this);
    }

    /// <summary>按帧号读取；同一个读取器只在一条线程上用。</summary>
    public sealed class Reader : IDisposable
    {
        private readonly GifFrameSpool _spool;
        private readonly FileStream _file;
        private byte[] _compressed = [];

        internal Reader(GifFrameSpool spool)
        {
            _spool = spool;
            _file = new FileStream(spool.Path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16);
        }

        /// <summary>把第 <paramref name="index"/> 帧解压进 <paramref name="pixels"/>（长度必须正好一帧）。</summary>
        public void Read(int index, Span<byte> pixels)
        {
            if (pixels.Length != _spool.FrameBytes) throw new ArgumentException($"一帧应为 {_spool.FrameBytes} 字节，实际 {pixels.Length}", nameof(pixels));
            var (offset, length, _) = _spool._frames[index];
            if (_compressed.Length < length) _compressed = new byte[length];
            _file.Position = offset;
            _file.ReadExactly(_compressed, 0, length);
            using var zlib = new ZLibStream(new MemoryStream(_compressed, 0, length, writable: false), CompressionMode.Decompress);
            zlib.ReadExactly(pixels);
        }

        public void Dispose() => _file.Dispose();
    }
}
