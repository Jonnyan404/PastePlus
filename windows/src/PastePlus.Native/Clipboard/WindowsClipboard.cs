using System.Runtime.InteropServices;
using System.Text;
using PastePlus.Core.Platform;
using PastePlus.Core.Records;
using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.System.Memory;
using Windows.Win32.System.Ole;

namespace PastePlus.Native.Clipboard;

/// <summary>
/// 基于 Win32 剪贴板 API 的 <see cref="IClipboard"/> 实现。
/// 监听用 AddClipboardFormatListener（事件驱动，不轮询）。
/// </summary>
/// <remarks>写入方法必须在 UI 线程调用：剪贴板所有者是 UI 线程上的隐藏窗口。</remarks>
public sealed class WindowsClipboard : IClipboard, IDisposable
{
    private readonly MessageWindow _window;
    private readonly uint _png = PInvoke.RegisterClipboardFormat("PNG");
    private readonly uint _richText = PInvoke.RegisterClipboardFormat("Rich Text Format");
    private readonly uint _csv = PInvoke.RegisterClipboardFormat("Csv");
    // 以下三种格式是密码管理器等应用用来声明“不要记录这次复制”的标记。
    private readonly uint _excludeFromMonitor = PInvoke.RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
    private readonly uint _canIncludeInHistory = PInvoke.RegisterClipboardFormat("CanIncludeInClipboardHistory");
    private readonly uint _viewerIgnore = PInvoke.RegisterClipboardFormat("Clipboard Viewer Ignore");
    // PastePlus 自己写入后的剪贴板序号，读到相同序号说明内容是自己写的。
    private uint _ownSequence;

    public WindowsClipboard(MessageWindow window)
    {
        _window = window;
        _window.Message += OnMessage;
        if (!PInvoke.AddClipboardFormatListener(_window.Hwnd))
        {
            throw new InvalidOperationException($"注册剪贴板监听失败：{Marshal.GetLastPInvokeError()}");
        }
    }

    public event EventHandler? Changed;

    private bool OnMessage(uint message, nuint wParam, nint lParam)
    {
        if (message != PInvoke.WM_CLIPBOARDUPDATE) return false;
        Changed?.Invoke(this, EventArgs.Empty);
        return true;
    }

    public async Task<ClipboardPayload?> ReadAsync(ClipboardHistoryLimits limits)
    {
        var snapshot = await ReadSnapshotAsync(limits);
        return snapshot switch
        {
            { Text: { } text } => new ClipboardPayload.Text(text),
            { Png: { } png } => new ClipboardPayload.Image(png),
            { Dib: { } dib } => await ImageCodec.DibToPngAsync(dib, limits.MaximumImagePixels) is { } converted ? new ClipboardPayload.Image(converted) : null,
            { Files: { } paths } => new ClipboardPayload.Files(paths),
            { ImageFile: { } file } => await ImageCodec.FileToPngAsync(file, limits.MaximumImageBytes, limits.MaximumImagePixels) is { } converted ? new ClipboardPayload.Image(converted) : null,
            _ => null,
        };
    }

    private sealed record Snapshot(string? Text = null, byte[]? Png = null, byte[]? Dib = null, string[]? Files = null, string? ImageFile = null);

    private static readonly string[] CacheFolders =
    [
        Path.GetTempPath(),
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
    ];

    private async Task<Snapshot?> ReadSnapshotAsync(ClipboardHistoryLimits limits)
    {
        var maximumImageBytes = limits.MaximumImageBytes;
        if (PInvoke.GetClipboardSequenceNumber() == _ownSequence) return null;
        if (!await TryOpenAsync(HWND.Null)) return null;
        try
        {
            if (IsSensitive()) return null;
            string[]? files = null;
            if (ReadBytes(15, 1024 * 1024) is { Length: >= 20 } drop)
            {
                files = ParseDropFiles(drop);
            }

            var hasText = PInvoke.IsClipboardFormatAvailable((uint)CLIPBOARD_FORMAT.CF_UNICODETEXT);
            var hasImage = PInvoke.IsClipboardFormatAvailable(_png)
                || PInvoke.IsClipboardFormatAvailable((uint)CLIPBOARD_FORMAT.CF_DIBV5)
                || PInvoke.IsClipboardFormatAvailable((uint)CLIPBOARD_FORMAT.CF_DIB);
            var isRichText = PInvoke.IsClipboardFormatAvailable(_richText) || PInvoke.IsClipboardFormatAvailable(_csv);

            var choice = ClipboardContentPolicy.Choose(files, hasText, hasImage, isRichText, CacheFolders);
            if (choice == ClipboardContentChoice.Files) return new Snapshot(Files: files);
            if (choice == ClipboardContentChoice.ImageFile) return new Snapshot(ImageFile: files![0]);
            if (choice == ClipboardContentChoice.Text)
            {
                // UTF-16 每个码元至少对应 1 个 UTF-8 字节，超过单条上限两倍的文本入库时必然被拒绝；
                // 先看内存块大小再拷贝，避免复制超大文本时整块读进内存。留一点余量给首尾空白和结尾的 \0。
                var textLimit = (long)limits.MaximumTextItemBytes * 2 + 64 * 1024;
                if (DataSize((uint)CLIPBOARD_FORMAT.CF_UNICODETEXT) > textLimit) throw new ClipboardRejectedException("文本超过单条上限");
                var bytes = ReadBytes((uint)CLIPBOARD_FORMAT.CF_UNICODETEXT, textLimit);
                return bytes is null ? null : new Snapshot(Text: DecodeUnicode(bytes));
            }
            if (choice != ClipboardContentChoice.Image) return null;

            if (PInvoke.IsClipboardFormatAvailable(_png))
            {
                if (DataSize(_png) > maximumImageBytes) throw new ClipboardRejectedException("图片超过大小上限");
                if (ReadBytes(_png, maximumImageBytes) is { } png) return new Snapshot(Png: png);
            }
            // DIB 没有压缩，转成 PNG 后通常会小很多，所以允许原始数据比图片上限大一些。
            var dibLimit = maximumImageBytes * 8;
            var dib = ReadBytes((uint)CLIPBOARD_FORMAT.CF_DIBV5, dibLimit) ?? ReadBytes((uint)CLIPBOARD_FORMAT.CF_DIB, dibLimit);
            return dib is null ? null : new Snapshot(Dib: dib);
        }
        finally
        {
            PInvoke.CloseClipboard();
        }
    }

    private static unsafe string[]? ParseDropFiles(byte[] drop)
    {
        var offset = BitConverter.ToInt32(drop, 0);
        if (offset < 20 || offset >= drop.Length) return null;
        var wide = BitConverter.ToInt32(drop, 16) != 0;
        var list = new List<string>();
        if (wide)
        {
            var span = MemoryMarshal.Cast<byte, char>(drop.AsSpan(offset, (drop.Length - offset) & ~1));
            var pos = 0;
            while (pos < span.Length && list.Count < 200)
            {
                var nul = span[pos..].IndexOf('\0');
                if (nul == 0) break;
                var segment = nul < 0 ? span[pos..] : span.Slice(pos, nul);
                if (segment.Length > 0) list.Add(new string(segment));
                if (nul < 0) break;
                pos += nul + 1;
            }
        }
        else
        {
            var bytes = drop.AsSpan(offset);
            var pos = 0;
            fixed (byte* basePtr = bytes)
            {
                while (pos < bytes.Length && list.Count < 200)
                {
                    var nul = bytes[pos..].IndexOf((byte)0);
                    if (nul == 0) break;
                    var len = nul < 0 ? bytes.Length - pos : nul;
                    if (len > 0)
                    {
                        var path = Marshal.PtrToStringAnsi((nint)(basePtr + pos), len);
                        if (!string.IsNullOrEmpty(path)) list.Add(path);
                    }
                    if (nul < 0) break;
                    pos += nul + 1;
                }
            }
        }
        return list.Count > 0 ? list.ToArray() : null;
    }

    private bool IsSensitive()
    {
        if (PInvoke.IsClipboardFormatAvailable(_excludeFromMonitor) || PInvoke.IsClipboardFormatAvailable(_viewerIgnore)) return true;
        // CanIncludeInClipboardHistory 的值为 DWORD 0 时表示不允许记录。
        return ReadBytes(_canIncludeInHistory, limit: 64) is { Length: >= 4 } flag && BitConverter.ToUInt32(flag) == 0;
    }

    public void WriteText(string text)
    {
        var bytes = Encoding.Unicode.GetBytes(text + '\0');
        Write([((uint)CLIPBOARD_FORMAT.CF_UNICODETEXT, bytes)]);
    }

    public async Task WriteImageAsync(byte[] png)
    {
        var dib = await ImageCodec.PngToDibAsync(png);
        Write([(_png, png), ((uint)CLIPBOARD_FORMAT.CF_DIB, dib)]);
    }

    public void WriteFiles(string[] paths)
    {
        if (paths.Length == 0 || paths.Any(path => !Path.IsPathFullyQualified(path) || path.Contains('\0'))) throw new ArgumentException("文件路径无效");
        var names = Encoding.Unicode.GetBytes(string.Join('\0', paths) + "\0\0");
        var drop = new byte[20 + names.Length]; BitConverter.GetBytes(20).CopyTo(drop, 0); BitConverter.GetBytes(1).CopyTo(drop, 16); names.CopyTo(drop, 20);
        Write([(15, drop)]);
    }

    private unsafe void Write(IReadOnlyList<(uint Format, byte[] Data)> items)
    {
        if (!TryOpen(_window.Hwnd)) throw new IOException(L("剪贴板被其他程序占用，请稍后重试。", "Clipboard is in use by another app. Please try again."));
        try
        {
            PInvoke.EmptyClipboard();
            foreach (var (format, data) in items)
            {
                var memory = PInvoke.GlobalAlloc(GLOBAL_ALLOC_FLAGS.GMEM_MOVEABLE, (nuint)data.Length);
                if (memory.IsNull) throw new OutOfMemoryException();
                var target = PInvoke.GlobalLock(memory);
                if (target is null)
                {
                    PInvoke.GlobalFree(memory);
                    throw new OutOfMemoryException();
                }
                Marshal.Copy(data, 0, (nint)target, data.Length);
                PInvoke.GlobalUnlock(memory);
                // 写入成功后内存归系统所有；失败时要自己释放。
                if (PInvoke.SetClipboardData(format, (HANDLE)memory.Value).IsNull)
                {
                    PInvoke.GlobalFree(memory);
                    throw new IOException(L("无法写入剪贴板，请稍后重试。", "Unable to write to the clipboard. Please try again."));
                }
            }
        }
        finally
        {
            _ownSequence = PInvoke.GetClipboardSequenceNumber();
            PInvoke.CloseClipboard();
        }
    }

    /// <summary>剪贴板同一时间只能被一个程序打开，读取时异步等待重试，避免阻塞界面线程。</summary>
    private static async Task<bool> TryOpenAsync(HWND owner)
    {
        for (var attempt = 0; attempt < 10; attempt++)
        {
            if (PInvoke.OpenClipboard(owner)) return true;
            if (attempt < 9) await Task.Delay(20);
        }
        return false;
    }

    /// <summary>剪贴板同一时间只能被一个程序打开，被占用时短暂重试。</summary>
    private static bool TryOpen(HWND owner)
    {
        for (var attempt = 0; attempt < 10; attempt++)
        {
            if (PInvoke.OpenClipboard(owner)) return true;
            Thread.Sleep(20);
        }
        return false;
    }

    /// <summary>某种格式的内存块大小；不存在时返回 0。</summary>
    private static unsafe long DataSize(uint format)
    {
        var handle = PInvoke.GetClipboardData(format);
        return handle.IsNull ? 0 : (long)PInvoke.GlobalSize((HGLOBAL)handle.Value);
    }

    /// <summary>读取某种格式的原始字节；不存在或超过 <paramref name="limit"/> 时返回 null。</summary>
    private static unsafe byte[]? ReadBytes(uint format, long limit = long.MaxValue)
    {
        var handle = PInvoke.GetClipboardData(format);
        if (handle.IsNull) return null;
        var memory = (HGLOBAL)handle.Value;
        var size = (long)PInvoke.GlobalSize(memory);
        if (size <= 0 || size > limit || size > int.MaxValue) return null;

        var source = PInvoke.GlobalLock(memory);
        if (source is null) return null;
        try
        {
            var bytes = new byte[size];
            Marshal.Copy((nint)source, bytes, 0, bytes.Length);
            return bytes;
        }
        finally
        {
            PInvoke.GlobalUnlock(memory);
        }
    }

    /// <summary>CF_UNICODETEXT 是以 \0 结尾的 UTF-16 文本，内存块末尾可能还有多余字节。</summary>
    private static string DecodeUnicode(byte[] bytes)
    {
        var text = MemoryMarshal.Cast<byte, char>(bytes.AsSpan(0, bytes.Length & ~1));
        var end = text.IndexOf('\0');
        return new string(end < 0 ? text : text[..end]);
    }

    public void Dispose()
    {
        PInvoke.RemoveClipboardFormatListener(_window.Hwnd);
        _window.Message -= OnMessage;
    }
}
