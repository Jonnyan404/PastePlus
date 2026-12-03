using System.Collections.Concurrent;
using PastePlus.Core.Diagnostics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.System.Com;
using Windows.Win32.UI.Shell;

namespace PastePlus.Native.Shell;

/// <summary>一张缩略图：预乘透明度的 BGRA，自上而下。</summary>
public sealed record FileThumbnail(byte[] Pixels, int Width, int Height);

/// <summary>
/// 文件卡片的缩略图（mac 用 Quick Look）：Windows 资源管理器同款的 Shell 缩略图，图片、视频、PDF 等有内容预览，
/// 其他文件是对应程序的图标。在专用 STA 线程上提取（Shell 扩展要求），界面线程只等结果。
/// </summary>
/// <remarks>
/// 个别文件类型的缩略图扩展可能卡住：单次超过 4 秒就放弃那条线程、换一条新的，后面的请求不受影响。
/// 最近 64 张按路径、修改时间和尺寸缓存。
/// </remarks>
public static class FileThumbnails
{
    private const int CacheSize = 64;
    private const int MaxAbandonedWorkers = 3;
    private const int MaxThumbnailDimension = 4096;
    private static readonly TimeSpan Timeout = TimeSpan.FromSeconds(4);
    private static readonly Lock Gate = new();
    private static readonly Dictionary<string, FileThumbnail> Cache = [];
    private static readonly LinkedList<string> Order = [];
    private static Worker? _worker;
    private static int _abandonedWorkers;

    /// <summary>取 <paramref name="path"/> 的缩略图，边长不超过 <paramref name="size"/> 像素；取不到返回 null。</summary>
    public static async Task<FileThumbnail?> GetAsync(string path, int size)
    {
        if (size <= 0) return null;
        var key = await Task.Run(() =>
        {
            try
            {
                var stamp = File.Exists(path) ? File.GetLastWriteTimeUtc(path).Ticks : Directory.Exists(path) ? 0 : -1;
                return stamp < 0 ? null : $"{path}|{stamp}|{size}";
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
            {
                return null;
            }
        }).ConfigureAwait(false);
        if (key is null) return null;

        lock (Gate)
        {
            if (Cache.TryGetValue(key, out var cached))
            {
                Order.Remove(key);
                Order.AddFirst(key);
                return cached;
            }
        }

        Worker? worker = null;
        var request = new Request(path, size);
        for (var attempt = 0; attempt < 3; attempt++)
        {
            lock (Gate)
            {
                if (_worker is null && Volatile.Read(ref _abandonedWorkers) >= MaxAbandonedWorkers) return null;
                worker = _worker ??= new Worker();
            }
            if (worker.TryEnqueue(request)) break;
            lock (Gate)
            {
                if (ReferenceEquals(_worker, worker)) _worker = null;
            }
            worker = null;
        }
        if (worker is null) return null;

        await request.Started.Task.ConfigureAwait(false);
        if (!request.Result.Task.IsCompleted)
        {
            using var delayCts = new CancellationTokenSource();
            var delayTask = Task.Delay(Timeout, delayCts.Token);
            var finished = await Task.WhenAny(request.Result.Task, delayTask).ConfigureAwait(false);
            delayCts.Cancel();
            if (finished != request.Result.Task)
            {
                Log.Warn($"文件缩略图超时，换一条线程：{Path.GetExtension(path)}");
                lock (Gate)
                {
                    if (ReferenceEquals(_worker, worker)) _worker = null;
                    if (worker.Abandon()) Interlocked.Increment(ref _abandonedWorkers);
                }
                return null;
            }
        }

        var thumbnail = await request.Result.Task.ConfigureAwait(false);
        if (thumbnail is null) return null;
        lock (Gate)
        {
            if (Cache.ContainsKey(key)) Order.Remove(key);
            Cache[key] = thumbnail;
            Order.AddFirst(key);
            while (Order.Count > CacheSize)
            {
                Cache.Remove(Order.Last!.Value);
                Order.RemoveLast();
            }
        }
        return thumbnail;
    }

    private sealed record Request(string Path, int Size)
    {
        public TaskCompletionSource Started { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource<FileThumbnail?> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private sealed class Worker
    {
        private readonly Lock _queueLock = new();
        private readonly BlockingCollection<Request> _queue = [];
        private volatile bool _abandoned;

        public Worker()
        {
            var thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 文件缩略图", Priority = ThreadPriority.BelowNormal };
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        public bool TryEnqueue(Request request)
        {
            lock (_queueLock)
            {
                if (_abandoned || _queue.IsAddingCompleted) return false;
                try
                {
                    _queue.Add(request);
                    return true;
                }
                catch (InvalidOperationException)
                {
                    return false;
                }
            }
        }

        /// <summary>卡住的线程不再接新请求，已排队的交给新线程重试不值得：直接按“没有缩略图”处理。</summary>
        public bool Abandon()
        {
            lock (_queueLock)
            {
                if (_abandoned) return false;
                _abandoned = true;
                _queue.CompleteAdding();
                while (_queue.TryTake(out var pending))
                {
                    pending.Started.TrySetResult();
                    pending.Result.TrySetResult(null);
                }
                return true;
            }
        }

        private void Run()
        {
            try
            {
                foreach (var request in _queue.GetConsumingEnumerable())
                {
                    request.Started.TrySetResult();
                    if (_abandoned) { request.Result.TrySetResult(null); continue; }
                    try { request.Result.TrySetResult(Extract(request.Path, request.Size)); }
                    catch (Exception error)
                    {
                        Log.Info($"取不到文件缩略图（{Path.GetExtension(request.Path)}）：{error.Message}");
                        request.Result.TrySetResult(null);
                    }
                }
            }
            finally
            {
                lock (_queueLock) _queue.Dispose();
                if (_abandoned) Interlocked.Decrement(ref _abandonedWorkers);
            }
        }
    }

    private static unsafe FileThumbnail? Extract(string path, int size)
    {
        IShellItemImageFactory* factory = null;
        HBITMAP bitmap = default;
        try
        {
            var iid = typeof(IShellItemImageFactory).GUID;
            fixed (char* name = path)
                if (PInvoke.SHCreateItemFromParsingName(new PCWSTR(name), null, &iid, (void**)&factory).Failed) return null;
            factory->GetImage(new SIZE(size, size), SIIGBF.SIIGBF_RESIZETOFIT, &bitmap);
            if (bitmap.IsNull) return null;
            BITMAP info;
            if (PInvoke.GetObject(bitmap, sizeof(BITMAP), &info) == 0 || info.bmWidth <= 0 || info.bmHeight == 0) return null;
            var width = info.bmWidth;
            var height = Math.Abs(info.bmHeight);
            if (width > MaxThumbnailDimension || height > MaxThumbnailDimension) return null;
            var byteCount = checked(width * height * 4);
            var header = new BITMAPINFO();
            header.bmiHeader.biSize = (uint)sizeof(BITMAPINFOHEADER);
            header.bmiHeader.biWidth = width;
            header.bmiHeader.biHeight = -height; // 自上而下
            header.bmiHeader.biPlanes = 1;
            header.bmiHeader.biBitCount = 32;
            var pixels = new byte[byteCount];
            var screen = PInvoke.GetDC(HWND.Null);
            if (screen.IsNull) return null;
            try
            {
                fixed (byte* target = pixels)
                    if (PInvoke.GetDIBits(screen, bitmap, 0, (uint)height, target, &header, DIB_USAGE.DIB_RGB_COLORS) == 0) return null;
            }
            finally { PInvoke.ReleaseDC(HWND.Null, screen); }
            // 照片的缩略图没有透明通道（全是 0）：当作不透明。图标带透明度，本来就是预乘的。
            var opaque = true;
            for (var offset = 3; offset < pixels.Length; offset += 4) if (pixels[offset] != 0) { opaque = false; break; }
            if (opaque) for (var offset = 3; offset < pixels.Length; offset += 4) pixels[offset] = 255;
            return new FileThumbnail(pixels, width, height);
        }
        finally
        {
            if (!bitmap.IsNull) PInvoke.DeleteObject(bitmap);
            if (factory is not null) factory->Release();
        }
    }
}
