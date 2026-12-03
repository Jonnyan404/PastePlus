using PastePlus.Core.Recording;

namespace PastePlus.Tests;

public sealed class GifFrameSpoolTests : IDisposable
{
    private readonly string _directory = Path.Combine(Path.GetTempPath(), "PastePlus-spool-" + Guid.NewGuid().ToString("N"));

    public GifFrameSpoolTests() => Directory.CreateDirectory(_directory);

    public void Dispose()
    {
        if (Directory.Exists(_directory)) Directory.Delete(_directory, recursive: true);
    }

    private static byte[] Frame(int seed, int bytes)
    {
        var pixels = new byte[bytes];
        var random = new Random(seed);
        // 一半随机（压不小）、一半纯色（压得很小），帧长短不一，检验偏移记录。
        random.NextBytes(pixels.AsSpan(0, bytes / 2));
        pixels.AsSpan(bytes / 2).Fill((byte)seed);
        return pixels;
    }

    [Fact]
    public void FramesRoundTripInAnyOrderFromOneFile()
    {
        const int bytes = 64 * 48 * 4;
        var spool = GifFrameSpool.Create(Path.Combine(_directory, "frames.bin"), bytes);
        var frames = Enumerable.Range(0, 12).Select(index => Frame(index, bytes)).ToArray();
        for (var index = 0; index < frames.Length; index++) spool.Append(frames[index], index / 15.0);
        spool.Complete();

        Assert.Equal(12, spool.Count);
        Assert.Single(Directory.GetFiles(_directory));
        var pixels = new byte[bytes];
        using (var reader = spool.OpenReader())
        {
            foreach (var index in new[] { 11, 0, 5, 5, 3, 10 })
            {
                reader.Read(index, pixels);
                Assert.Equal(frames[index], pixels);
                Assert.Equal(index / 15.0, spool.TimeAt(index), 9);
            }
        }
        // 导出失败重试：可以再读一遍；读完不占用文件，临时文件夹能删掉。
        using (var again = spool.OpenReader()) again.Read(7, pixels);
        Assert.Equal(frames[7], pixels);
    }

    [Fact]
    public void ReadingWaitsForCompletionAndAppendingStopsAfterIt()
    {
        var spool = GifFrameSpool.Create(Path.Combine(_directory, "frames.bin"), 16);
        spool.Append(new byte[16], 0);
        Assert.Throws<InvalidOperationException>(() => spool.OpenReader());
        Assert.Throws<ArgumentException>(() => spool.Append(new byte[8], 0.1));
        spool.Complete();
        spool.Complete();
        Assert.Throws<InvalidOperationException>(() => spool.Append(new byte[16], 0.2));
        using var reader = spool.OpenReader();
        Assert.Throws<ArgumentException>(() => reader.Read(0, new byte[15]));
    }
}
