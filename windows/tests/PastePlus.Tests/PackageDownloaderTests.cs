using System.Net;
using System.Net.Http.Headers;
using PastePlus.Updates;

namespace PastePlus.Tests;

public class PackageDownloaderTests
{
    private static readonly byte[] Data = Enumerable.Range(0, 300_000).Select(index => (byte)(index * 7)).ToArray();
    private static readonly Uri Url = new("https://example.com/updates/PastePlus-1.0.0-full.nupkg");

    [Fact]
    public async Task ResumesFromWhereTheConnectionDropped()
    {
        var handler = new FakeHandler((request, call) => call == 1
            ? Respond(HttpStatusCode.OK, new BreakingStream(Data, breakAfter: 120_000), Data.Length)
            : Partial(request));
        var path = TempFile();
        var reports = new List<DownloadProgress>();

        await Downloader(handler).DownloadAsync(Url, path, Data.Length, reports.Add);

        Assert.Equal(Data, await File.ReadAllBytesAsync(path));
        Assert.Equal(120_000, handler.Requests[1].Headers.Range?.Ranges.Single().From);
        Assert.Contains(reports, report => report.Reconnecting);
        Assert.Equal(new DownloadProgress(Data.Length, Data.Length, reports[^1].BytesPerSecond), reports[^1]);
    }

    [Fact]
    public async Task StartsOverWhenServerIgnoresRange()
    {
        var handler = new FakeHandler((_, call) => call == 1
            ? Respond(HttpStatusCode.OK, new BreakingStream(Data, breakAfter: 50_000), Data.Length)
            : Respond(HttpStatusCode.OK, new MemoryStream(Data), Data.Length));
        var path = TempFile();

        await Downloader(handler).DownloadAsync(Url, path, Data.Length, _ => { });

        Assert.Equal(Data, await File.ReadAllBytesAsync(path));
    }

    [Fact]
    public async Task GivesUpWhenNoDataArrivesAfterAllAttempts()
    {
        var handler = new FakeHandler((_, _) => Respond(HttpStatusCode.OK, new StallingStream(), Data.Length));

        await Assert.ThrowsAsync<TimeoutException>(() => Downloader(handler, maxAttempts: 2).DownloadAsync(Url, TempFile(), Data.Length, _ => { }));
        Assert.Equal(2, handler.Requests.Count);
    }

    [Fact]
    public async Task DoesNotRetryMissingPackage()
    {
        var handler = new FakeHandler((_, _) => new HttpResponseMessage(HttpStatusCode.NotFound));

        await Assert.ThrowsAsync<HttpRequestException>(() => Downloader(handler).DownloadAsync(Url, TempFile(), Data.Length, _ => { }));
        Assert.Single(handler.Requests);
    }

    [Fact]
    public void DescribesSizeAndSpeed()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal("12.5 / 35.0 MB · 320 KB/s", new DownloadProgress(13_107_200, 36_700_160, 327_680).Describe());
        Assert.Equal("1.0 / 2.0 MB · 1.5 MB/s", new DownloadProgress(1_048_576, 2_097_152, 1_572_864).Describe());
        Assert.Equal("1.0 / 2.0 MB · 连接中断，正在重新连接…", new DownloadProgress(1_048_576, 2_097_152, 0, Reconnecting: true).Describe());
        Assert.Equal(50, new DownloadProgress(1, 2, 0).Percent);
        Assert.Equal(0, new DownloadProgress(5, null, 0).Percent);
    }

    private static PackageDownloader Downloader(FakeHandler handler, int maxAttempts = 4) =>
        new(handler, stallTimeout: TimeSpan.FromMilliseconds(200), maxAttempts: maxAttempts, retryDelay: TimeSpan.Zero);

    private static string TempFile() => Path.Combine(Path.GetTempPath(), $"pp-download-{Guid.NewGuid():N}.nupkg");

    private static HttpResponseMessage Respond(HttpStatusCode status, Stream body, long length)
    {
        var content = new StreamContent(body);
        content.Headers.ContentLength = length;
        return new HttpResponseMessage(status) { Content = content };
    }

    private static HttpResponseMessage Partial(HttpRequestMessage request)
    {
        var from = request.Headers.Range!.Ranges.Single().From!.Value;
        var response = Respond(HttpStatusCode.PartialContent, new MemoryStream(Data, (int)from, Data.Length - (int)from), Data.Length - from);
        response.Content.Headers.ContentRange = new ContentRangeHeaderValue(from, Data.Length - 1, Data.Length);
        return response;
    }

    private sealed class FakeHandler(Func<HttpRequestMessage, int, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<HttpRequestMessage> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            return Task.FromResult(respond(request, Requests.Count));
        }
    }

    /// <summary>读到 breakAfter 字节后连接断开。</summary>
    private sealed class BreakingStream(byte[] data, int breakAfter) : MemoryStream(data, 0, breakAfter)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            var read = await base.ReadAsync(buffer, cancellationToken);
            return read > 0 ? read : throw new IOException("connection reset");
        }
    }

    /// <summary>一直不给数据。</summary>
    private sealed class StallingStream : MemoryStream
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return 0;
        }
    }
}
