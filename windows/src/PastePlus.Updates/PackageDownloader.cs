using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using PastePlus.Core.Diagnostics;

namespace PastePlus.Updates;

/// <summary>更新包下载进度。<see cref="Reconnecting"/> 为 true 表示连接断了，正在等待重连。</summary>
public readonly record struct DownloadProgress(long Received, long? Total, double BytesPerSecond, bool Reconnecting = false)
{
    public int Percent => Total is > 0 ? (int)Math.Clamp(Received * 100 / Total.Value, 0, 100) : 0;

    /// <summary>设置页显示用，例如「12.3 / 35.5 MB · 320 KB/s」。</summary>
    public string Describe()
    {
        var size = Total is > 0 ? $"{Megabytes(Received)} / {Megabytes(Total.Value)} MB" : $"{Megabytes(Received)} MB";
        if (Reconnecting) return L($"{size} · 连接中断，正在重新连接…", $"{size} · Connection lost, reconnecting…");
        return $"{size} · {Speed(BytesPerSecond)}";
    }

    private static string Megabytes(long bytes) => (bytes / 1024d / 1024d).ToString("0.0");

    private static string Speed(double bytesPerSecond) =>
        bytesPerSecond >= 1024 * 1024 ? $"{bytesPerSecond / 1024 / 1024:0.0} MB/s" : $"{Math.Max(0, bytesPerSecond) / 1024:0} KB/s";
}

/// <summary>
/// 下载更新包：替代 Velopack 自带的下载（它只报百分比、连接卡住会一直等）。
/// 30 秒收不到数据就断开重连，从已下载的位置续传（服务器不支持续传时从头下）；
/// 进度带已下载字节和速度，带宽很小、百分比长时间不动时用户也能看到在下载。
/// 下载完的校验仍由 Velopack 按索引里的 SHA256 做。
/// </summary>
public sealed class PackageDownloader : IDisposable
{
    public static readonly TimeSpan DefaultStallTimeout = TimeSpan.FromSeconds(30);
    public const int DefaultMaxAttempts = 6;
    public const long DefaultMaximumBytes = 512L * 1024 * 1024;
    private static readonly TimeSpan ReportInterval = TimeSpan.FromMilliseconds(250);
    private static readonly TimeSpan SpeedWindow = TimeSpan.FromSeconds(4);

    private readonly HttpClient _http;
    private readonly bool _ownsHttp;
    private readonly TimeSpan _stallTimeout;
    private readonly int _maxAttempts;
    private readonly TimeSpan _retryDelay;

    public PackageDownloader(HttpMessageHandler? handler = null, TimeSpan? stallTimeout = null, int maxAttempts = DefaultMaxAttempts, TimeSpan? retryDelay = null)
    {
        _ownsHttp = handler is null;
        _http = handler is null ? new HttpClient() : new HttpClient(handler, disposeHandler: false);
        // 整体不设超时：35 MB 在慢速网络上可能要好几分钟；卡住由下面的无数据超时处理。
        _http.Timeout = Timeout.InfiniteTimeSpan;
        _http.DefaultRequestHeaders.UserAgent.ParseAdd("PastePlus-Updater");
        _stallTimeout = stallTimeout ?? DefaultStallTimeout;
        _maxAttempts = Math.Max(1, maxAttempts);
        _retryDelay = retryDelay ?? TimeSpan.FromSeconds(2);
    }

    public async Task DownloadAsync(Uri url, string path, long? expectedSize, Action<DownloadProgress> progress, CancellationToken cancel = default)
    {
        await using var file = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true);
        var received = 0L;
        var total = expectedSize is > 0 ? expectedSize : null;
        var maxAllowed = expectedSize is > 0 ? expectedSize.Value : DefaultMaximumBytes;
        var meter = new SpeedMeter();
        var lastReport = -ReportInterval;
        var buffer = new byte[81920];
        var abort = false;
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                using var attemptCts = CancellationTokenSource.CreateLinkedTokenSource(cancel);
                using var request = new HttpRequestMessage(HttpMethod.Get, url);
                if (received > 0) request.Headers.Range = new RangeHeaderValue(received, null);
                HttpResponseMessage response;
                attemptCts.CancelAfter(_stallTimeout);
                try { response = await _http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, attemptCts.Token); }
                catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
                {
                    throw new TimeoutException(L($"连接更新服务器超时（{_stallTimeout.TotalSeconds:0} 秒没有响应）", $"Timed out connecting to update server ({_stallTimeout.TotalSeconds:0}s without response)"));
                }
                finally
                {
                    if (!attemptCts.IsCancellationRequested) attemptCts.CancelAfter(Timeout.InfiniteTimeSpan);
                }
                using (response)
                {
                    if (received > 0 && response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable)
                    {
                        Log.Warn($"更新包续传返回 416（已下载 {received} 字节），从头下载");
                        received = 0;
                        file.SetLength(0);
                        file.Position = 0;
                        total = expectedSize is > 0 ? expectedSize : null;
                        throw new IOException(L("服务器返回 416，需要从头下载", "Server returned 416; restarting download from the beginning"));
                    }
                    response.EnsureSuccessStatusCode();
                    if (received > 0 && (response.StatusCode != HttpStatusCode.PartialContent || response.Content.Headers.ContentRange?.From != received))
                    {
                        // 服务器没按续传返回：丢掉已下的部分，这次从头写。
                        Log.Warn($"更新包续传未被接受（{(int)response.StatusCode}），从头下载");
                        received = 0;
                        file.SetLength(0);
                        file.Position = 0;
                        if (response.StatusCode == HttpStatusCode.PartialContent) throw new IOException(L("续传位置与已下载的不一致", "Resume offset did not match downloaded bytes"));
                    }
                    total ??= response.Content.Headers.ContentRange?.Length ?? (response.Content.Headers.ContentLength is { } length ? received + length : null);
                    await using var stream = await response.Content.ReadAsStreamAsync(cancel);
                    while (true)
                    {
                        int read;
                        attemptCts.CancelAfter(_stallTimeout);
                        try { read = await stream.ReadAsync(buffer, attemptCts.Token); }
                        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
                        {
                            throw new TimeoutException(L($"下载更新卡住了（{_stallTimeout.TotalSeconds:0} 秒没有收到数据）", $"Update download stalled ({_stallTimeout.TotalSeconds:0}s without data)"));
                        }
                        finally
                        {
                            if (!attemptCts.IsCancellationRequested) attemptCts.CancelAfter(Timeout.InfiniteTimeSpan);
                        }
                        if (read == 0) break;
                        if (total is { } max && received + read > max)
                        {
                            abort = true;
                            throw new IOException(L($"更新包大小超出预期（{received + read} / {max} 字节）", $"Update package exceeded expected size ({received + read} / {max} bytes)"));
                        }
                        if (received + read > maxAllowed)
                        {
                            abort = true;
                            throw new IOException(L($"更新包大小超出上限（{received + read} / {maxAllowed} 字节）", $"Update package exceeded maximum size ({received + read} / {maxAllowed} bytes)"));
                        }
                        await file.WriteAsync(buffer.AsMemory(0, read), cancel);
                        received += read;
                        var now = meter.Add(received);
                        if (now - lastReport >= ReportInterval)
                        {
                            lastReport = now;
                            progress(new DownloadProgress(received, total, meter.BytesPerSecond));
                        }
                    }
                }
                if (total is { } expected && received != expected)
                {
                    if (received > expected) abort = true;
                    throw new IOException(received < expected
                        ? L($"连接提前结束（{received} / {expected} 字节）", $"Connection closed early ({received} / {expected} bytes)")
                        : L($"更新包大小超出预期（{received} / {expected} 字节）", $"Update package exceeded expected size ({received} / {expected} bytes)"));
                }
                await file.FlushAsync(cancel);
                progress(new DownloadProgress(received, total, meter.BytesPerSecond));
                return;
            }
            catch (Exception error) when (!abort && !cancel.IsCancellationRequested && attempt < _maxAttempts && IsTransient(error))
            {
                Log.Warn($"下载更新包第 {attempt} 次中断，已下载 {received} 字节：{error.Message}");
                progress(new DownloadProgress(received, total, 0, Reconnecting: true));
                await Task.Delay(_retryDelay * attempt, cancel);
                meter.Reset();
            }
        }
    }

    public void Dispose()
    {
        if (_ownsHttp) _http.Dispose();
    }

    /// <summary>网络类错误可重试；404 这类服务器明确拒绝的不重试。</summary>
    private static bool IsTransient(Exception error) => error switch
    {
        HttpRequestException { StatusCode: { } status } => (int)status >= 500 || status is HttpStatusCode.RequestTimeout or HttpStatusCode.TooManyRequests,
        HttpRequestException or IOException or TimeoutException => true,
        _ => false,
    };

    /// <summary>最近几秒的平均速度。</summary>
    private sealed class SpeedMeter
    {
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly Queue<(TimeSpan Time, long Bytes)> _samples = new();

        public double BytesPerSecond { get; private set; }

        public TimeSpan Add(long received)
        {
            var now = _clock.Elapsed;
            _samples.Enqueue((now, received));
            while (_samples.Count > 2 && now - _samples.Peek().Time > SpeedWindow) _samples.Dequeue();
            var (start, bytes) = _samples.Peek();
            var seconds = (now - start).TotalSeconds;
            if (seconds > 0.2) BytesPerSecond = (received - bytes) / seconds;
            return now;
        }

        public void Reset()
        {
            _samples.Clear();
            BytesPerSecond = 0;
        }
    }
}
