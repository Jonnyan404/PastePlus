using System.ComponentModel;
using System.Runtime.InteropServices;
using PastePlus.Core.Presentation;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace PastePlus.Native.Capture;

/// <summary>冻结单块屏幕的原始像素；静态截图使用 GDI，后续录屏单独接入增量抓帧。</summary>
public sealed record ScreenFrame(int X, int Y, int Width, int Height, byte[] Pixels)
{
    public async Task<byte[]> PngAsync(CaptureRegion region)
    {
        if (!region.IsValid || region.X < 0 || region.Y < 0
            || (long)region.X + region.Width > Width
            || (long)region.Y + region.Height > Height)
            throw new ArgumentOutOfRangeException(nameof(region));
        var cropped = new byte[checked(region.Width * region.Height * 4)];
        for (var row = 0; row < region.Height; row++)
            System.Buffer.BlockCopy(Pixels, ((region.Y + row) * Width + region.X) * 4, cropped, row * region.Width * 4, region.Width * 4);
        using var stream = new InMemoryRandomAccessStream();
        var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, (uint)region.Width, (uint)region.Height, 96, 96, cropped);
        await encoder.FlushAsync();
        using var reader = new DataReader(stream.GetInputStreamAt(0));
        await reader.LoadAsync((uint)stream.Size);
        var result = new byte[stream.Size];
        reader.ReadBytes(result);
        return result;
    }
}

public static partial class ScreenCapture
{
    /// <summary>后台读取桌面像素；任一步失败都释放 GDI 资源并报告错误。</summary>
    public static ScreenFrame Freeze(int x, int y, int width, int height, bool cursor = false, string? keyLabel = null)
    {
        if (width <= 0 || height <= 0) throw new ArgumentOutOfRangeException(nameof(width));
        var pixels = new byte[checked(width * height * 4)];
        var desktop = GetDC(0);
        if (desktop == 0) throw new Win32Exception();
        nint memory = 0;
        nint bitmap = 0;
        nint previous = 0;
        try
        {
            memory = CreateCompatibleDC(desktop);
            if (memory == 0) throw new Win32Exception();
            bitmap = CreateCompatibleBitmap(desktop, width, height);
            if (bitmap == 0) throw new Win32Exception();
            previous = SelectObject(memory, bitmap);
            if (previous == 0 || previous == -1) throw new Win32Exception();
            if (!BitBlt(memory, 0, 0, width, height, desktop, x, y, 0x40CC0020)) throw new Win32Exception();
            if (cursor)
            {
                var cursorInfo = new CursorInfo { Size = Marshal.SizeOf<CursorInfo>() };
                if (GetCursorInfo(ref cursorInfo) && cursorInfo.Flags == 1 && GetIconInfo(cursorInfo.Cursor, out var icon))
                {
                    try { DrawIconEx(memory, cursorInfo.X - x - (int)icon.HotspotX, cursorInfo.Y - y - (int)icon.HotspotY, cursorInfo.Cursor, 0, 0, 0, 0, 3); }
                    finally { if (icon.Mask != 0) DeleteObject(icon.Mask); if (icon.Color != 0) DeleteObject(icon.Color); }
                }
            }
            if (!string.IsNullOrEmpty(keyLabel))
            {
                var bounds = new TextRect { Left = Math.Max(0, width / 2 - 160), Top = Math.Max(0, height - 64), Right = Math.Min(width, width / 2 + 160), Bottom = height - 12 };
                SetBkMode(memory, 2); SetBkColor(memory, 0x00221712); SetTextColor(memory, 0x00F8F2EE);
                DrawText(memory, keyLabel, keyLabel.Length, ref bounds, 0x0001 | 0x0004 | 0x0020);
            }
            SelectObject(memory, previous);
            previous = 0;
            var info = new BitmapInfo { Size = 40, Width = width, Height = -height, Planes = 1, BitCount = 32 };
            if (GetDIBits(memory, bitmap, 0, (uint)height, pixels, ref info, 0) != height) throw new Win32Exception();
            return new ScreenFrame(x, y, width, height, pixels);
        }
        finally
        {
            if (previous != 0 && previous != -1) SelectObject(memory, previous);
            if (bitmap != 0) DeleteObject(bitmap);
            if (memory != 0) DeleteDC(memory);
            ReleaseDC(0, desktop);
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfo
    {
        public uint Size;
        public int Width, Height;
        public ushort Planes, BitCount;
        public uint Compression, SizeImage;
        public int XPelsPerMeter, YPelsPerMeter;
        public uint ClrUsed, ClrImportant, Color;
    }

    [StructLayout(LayoutKind.Sequential)] private struct CursorInfo { public int Size, Flags; public nint Cursor; public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct IconInfo { public int IsIcon; public uint HotspotX, HotspotY; public nint Mask, Color; }
    [StructLayout(LayoutKind.Sequential)] private struct TextRect { public int Left, Top, Right, Bottom; }
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetCursorInfo(ref CursorInfo info);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetIconInfo(nint cursor, out IconInfo info);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DrawIconEx(nint context, int x, int y, nint icon, int width, int height, uint step, nint brush, uint flags);
    [LibraryImport("gdi32.dll")] private static partial int SetBkMode(nint context, int mode);
    [LibraryImport("gdi32.dll")] private static partial uint SetBkColor(nint context, uint color);
    [LibraryImport("gdi32.dll")] private static partial uint SetTextColor(nint context, uint color);
    [LibraryImport("user32.dll", EntryPoint = "DrawTextW", StringMarshalling = StringMarshalling.Utf16)] private static partial int DrawText(nint context, string text, int length, ref TextRect bounds, uint format);

    [LibraryImport("user32.dll", SetLastError = true)] private static partial nint GetDC(nint window);
    [LibraryImport("user32.dll")] private static partial int ReleaseDC(nint window, nint context);
    [LibraryImport("gdi32.dll", SetLastError = true)] private static partial nint CreateCompatibleDC(nint context);
    [LibraryImport("gdi32.dll", SetLastError = true)] private static partial nint CreateCompatibleBitmap(nint context, int width, int height);
    [LibraryImport("gdi32.dll", SetLastError = true)] private static partial nint SelectObject(nint context, nint item);
    [LibraryImport("gdi32.dll", SetLastError = true)] [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool BitBlt(nint target, int x, int y, int width, int height, nint source, int sourceX, int sourceY, uint operation);
    [LibraryImport("gdi32.dll", SetLastError = true)] private static partial int GetDIBits(nint context, nint bitmap, uint start, uint lines, [Out] byte[] pixels, ref BitmapInfo info, uint usage);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteObject(nint item);
    [LibraryImport("gdi32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool DeleteDC(nint context);
}
