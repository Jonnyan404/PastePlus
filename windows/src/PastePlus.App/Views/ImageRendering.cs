using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace PastePlus.App.Views;

/// <summary>预览与导出共用 WinUI 视觉树；按指定像素渲染，保留中文排版与透明度。</summary>
internal static class ImageRendering
{
    public static async Task<byte[]> PngAsync(FrameworkElement element, int width, int height)
    {
        element.UpdateLayout();
        var bitmap = new RenderTargetBitmap();
        await bitmap.RenderAsync(element, width, height);
        if (bitmap.PixelWidth != width || bitmap.PixelHeight != height)
            throw new InvalidOperationException(L("截图超出当前图形设备可渲染的尺寸", "Image exceeds the maximum render size of this graphics device"));
        var buffer = await bitmap.GetPixelsAsync();
        using var reader = DataReader.FromBuffer(buffer);
        var pixels = new byte[buffer.Length];
        reader.ReadBytes(pixels);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, pixels);
        await encoder.FlushAsync();
        using var encoded = new DataReader(stream.GetInputStreamAt(0));
        await encoded.LoadAsync((uint)stream.Size);
        var png = new byte[stream.Size];
        encoded.ReadBytes(png);
        return png;
    }

    /// <summary>
    /// 直接把 BGRA 像素交给界面显示，不经过 PNG 编码再解码（4K 整屏来回一趟要几百毫秒）。
    /// 截图的冻结画面没有透明度，按不透明处理。
    /// </summary>
    public static async Task<SoftwareBitmapSource> FromPixelsAsync(byte[] pixels, int width, int height, bool premultipliedAlpha = false)
    {
        using var writer = new DataWriter();
        writer.WriteBytes(pixels);
        using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(writer.DetachBuffer(), BitmapPixelFormat.Bgra8, width, height,
            premultipliedAlpha ? BitmapAlphaMode.Premultiplied : BitmapAlphaMode.Ignore);
        var source = new SoftwareBitmapSource();
        await source.SetBitmapAsync(bitmap);
        return source;
    }

    public static async Task<BitmapImage> LoadAsync(byte[] png)
    {
        using var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(png);
            await writer.StoreAsync();
            writer.DetachStream();
        }
        stream.Seek(0);
        var bitmap = new BitmapImage();
        await bitmap.SetSourceAsync(stream);
        return bitmap;
    }

    public static async Task SaveAsync(byte[] png)
    {
        var downloads = Windows.Storage.UserDataPaths.GetDefault().Downloads;
        Directory.CreateDirectory(downloads);
        var path = System.IO.Path.Combine(downloads, $"PastePlus-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.png");
        await using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, useAsync: true);
        await file.WriteAsync(png);
    }

    public static async Task<bool> SaveAsAsync(byte[] png, nint owner)
    {
        var path = Native.Windowing.SaveFileDialog.Choose(owner, "png", L("保存图片", "Save Image"));
        if (path is null) return false;
        var directory = Path.GetDirectoryName(path);
        if (string.IsNullOrEmpty(directory)) directory = Path.GetTempPath();
        var temporary = Path.Combine(directory, ".PastePlus-" + Guid.NewGuid().ToString("N"));
        try { await File.WriteAllBytesAsync(temporary, png); File.Move(temporary, path, overwrite: true); }
        finally { try { File.Delete(temporary); } catch { } }
        return true;
    }
}
