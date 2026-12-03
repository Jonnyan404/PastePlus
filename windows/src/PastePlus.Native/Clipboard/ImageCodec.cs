using PastePlus.Core.Records;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace PastePlus.Native.Clipboard;

/// <summary>用系统的 WinRT 图片编解码器在剪贴板位图（DIB）和 PNG 之间转换。</summary>
internal static class ImageCodec
{
    /// <summary>
    /// 位图头里的宽高可能远大于实际数据（例如 RLE 压缩），解码会按头里的尺寸分配内存；
    /// 先按像素上限检查头部尺寸，超限时不解码。
    /// </summary>
    public static async Task<byte[]?> DibToPngAsync(byte[] dib, long maximumPixels)
    {
        var bmp = DibConverter.ToBmpFile(dib);
        if (bmp is null) return null;

        using var input = await ToStreamAsync(bmp);
        var decoder = await BitmapDecoder.CreateAsync(BitmapDecoder.BmpDecoderId, input);
        if ((long)decoder.PixelWidth * decoder.PixelHeight > maximumPixels) throw new ClipboardRejectedException("图片超过像素上限");
        // PNG 使用非预乘的透明通道（Straight）。
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight);
        return await EncodeAsync(BitmapEncoder.PngEncoderId, bitmap);
    }

    /// <summary>
    /// 读取应用缓存里的图片文件（钉钉等复制图片时只给文件路径）。PNG 原样使用，其他格式转成 PNG；
    /// 文件不存在、太大或解码失败时返回 null，这次复制不记录。
    /// </summary>
    public static async Task<byte[]?> FileToPngAsync(string path, long maximumBytes, long maximumPixels)
    {
        try
        {
            // 非 PNG 转码后通常会变大或变小，原始文件按 PNG 上限的两倍放宽；用流式读取并限额，避免 TOCTOU 竞争读入超大文件。
            var limit = maximumBytes * 2;
            await using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, FileOptions.Asynchronous | FileOptions.SequentialScan);
            if (file.Length == 0 || file.Length > limit) return null;
            using var memory = new MemoryStream((int)Math.Min(file.Length, limit));
            var buffer = new byte[81920];
            long total = 0;
            while (true)
            {
                var read = await file.ReadAsync(buffer);
                if (read == 0) break;
                total += read;
                if (total > limit) return null;
                memory.Write(buffer, 0, read);
            }
            if (total == 0) return null;
            var bytes = memory.ToArray();
            using var input = await ToStreamAsync(bytes);
            var decoder = await BitmapDecoder.CreateAsync(input);
            if ((long)decoder.PixelWidth * decoder.PixelHeight > maximumPixels) throw new ClipboardRejectedException("图片超过像素上限");
            if (decoder.DecoderInformation.CodecId == BitmapDecoder.PngDecoderId && bytes.Length <= maximumBytes) return bytes;
            using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight);
            return await EncodeAsync(BitmapEncoder.PngEncoderId, bitmap);
        }
        catch (Exception error) when (error is not ClipboardRejectedException) // 系统解码器对无法识别的文件抛出普通 Exception
        {
            return null;
        }
    }

    /// <summary>PNG 转成不带 14 字节文件头的 DIB，写给只认 CF_DIB 的老程序。</summary>
    public static async Task<byte[]> PngToDibAsync(byte[] png)
    {
        using var input = await ToStreamAsync(png);
        var decoder = await BitmapDecoder.CreateAsync(BitmapDecoder.PngDecoderId, input);
        using var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Straight);
        var bmp = await EncodeAsync(BitmapEncoder.BmpEncoderId, bitmap);
        return bmp[14..];
    }

    private static async Task<byte[]> EncodeAsync(Guid encoderId, SoftwareBitmap bitmap)
    {
        using var output = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(encoderId, output);
        encoder.SetSoftwareBitmap(bitmap);
        await encoder.FlushAsync();

        using var reader = new DataReader(output.GetInputStreamAt(0));
        await reader.LoadAsync((uint)output.Size);
        var bytes = new byte[output.Size];
        reader.ReadBytes(bytes);
        return bytes;
    }

    private static async Task<InMemoryRandomAccessStream> ToStreamAsync(byte[] bytes)
    {
        var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(bytes);
            await writer.StoreAsync();
            await writer.FlushAsync();
            writer.DetachStream();
        }
        stream.Seek(0);
        return stream;
    }
}
