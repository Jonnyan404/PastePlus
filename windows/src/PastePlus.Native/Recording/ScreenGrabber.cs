using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Direct3D;
using Windows.Win32.Graphics.Direct3D11;
using Windows.Win32.Graphics.Dxgi;
using Windows.Win32.Graphics.Dxgi.Common;
using Windows.Win32.Graphics.Gdi;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Recording;

/// <summary>
/// 录屏抓帧：优先用 DXGI 桌面复制（显卡里裁出选区再回读，画面没变时不拷贝），不可用时退回 GDI BitBlt。
/// 帧放在 DIB 里，光标用系统当前的光标句柄画上去（各种光标形状都对），之后可以直接用 GDI 画按键文字。
/// </summary>
/// <remarks>只在创建它的那条线程上使用（D3D 即时上下文和 GDI 对象都不跨线程）。</remarks>
public sealed unsafe class ScreenGrabber : IDisposable
{
    private readonly int _x;
    private readonly int _y;
    private Surface? _desktop;
    private Surface? _capture;
    private Surface? _scaled;
    private DesktopDuplication? _duplication;
    private int _duplicationFailures;

    /// <param name="x">选区左上角（虚拟桌面的物理像素坐标）。</param>
    /// <param name="outputWidth">输出宽度；比选区小时用 GDI 的 HALFTONE 模式缩小（按面积平均，不会出摩尔纹）。</param>
    public ScreenGrabber(int x, int y, int width, int height, int outputWidth, int outputHeight, bool useDuplication = true)
    {
        _x = x;
        _y = y;
        Width = width;
        Height = height;
        try
        {
            _desktop = new Surface(width, height);
            _capture = new Surface(width, height);
            if (outputWidth != width || outputHeight != height)
            {
                _scaled = new Surface(outputWidth, outputHeight);
                PInvoke.SetStretchBltMode(_scaled.Dc, STRETCH_BLT_MODE.HALFTONE);
                PInvoke.SetBrushOrgEx(_scaled.Dc, 0, 0, null);
            }
            // 先用 GDI 抓一张：桌面复制在画面变化之前拿不到第一帧。
            CaptureGdi();
            if (useDuplication)
            {
                try
                {
                    _duplication = DesktopDuplication.TryCreate(x, y, width, height);
                }
                catch (Exception error)
                {
                    Log.Warn($"桌面复制不可用，改用 GDI 抓帧：{error.Message}");
                }
            }
            Log.Info($"抓帧：{Method}，选区 {width}x{height}，输出 {OutputWidth}x{OutputHeight}");
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    public int Width { get; }
    public int Height { get; }
    public int OutputWidth => _scaled?.Width ?? Width;
    public int OutputHeight => _scaled?.Height ?? Height;
    public string Method => _duplication is null ? "GDI" : "DXGI 桌面复制";

    /// <summary>输出帧（BGRA，自上而下，每行 OutputWidth × 4 字节）。叠加层直接画在上面。</summary>
    public Span<byte> Output => OutputSurface.Pixels;

    /// <summary>输出帧（像素 + GDI 设备上下文），叠加层和按键文字画在上面。</summary>
    internal Surface OutputSurface => _scaled ?? _capture!;

    /// <summary>抓一帧（画面没变时保留上一帧的像素），按需画上光标、缩放到输出尺寸。</summary>
    public void Capture(bool cursor)
    {
        var desktop = _desktop!;
        var capture = _capture!;
        if (_duplication is { } duplication)
        {
            try
            {
                duplication.Capture(desktop.Bits, desktop.Stride);
                _duplicationFailures = 0;
            }
            catch (Exception error)
            {
                // 显卡驱动重置、切换用户、安全桌面（UAC）等：连续失败几次就整段改用 GDI。
                if (++_duplicationFailures >= 3)
                {
                    Log.Warn($"桌面复制连续失败，本次录屏改用 GDI：{error.Message}");
                    duplication.Dispose();
                    _duplication = null;
                }
                CaptureGdi();
            }
        }
        else
        {
            CaptureGdi();
        }
        // 从干净的桌面帧复制到合成表面，防止光标与叠加层在静止帧上反复叠加拖影。
        var byteCount = (long)desktop.Stride * Height;
        Buffer.MemoryCopy(desktop.Bits, capture.Bits, byteCount, byteCount);
        if (cursor) DrawCursor(capture);
        if (_scaled is { } scaled)
        {
            PInvoke.StretchBlt(scaled.Dc, 0, 0, scaled.Width, scaled.Height, capture.Dc, 0, 0, Width, Height, ROP_CODE.SRCCOPY);
        }
        PInvoke.GdiFlush();
    }

    private void CaptureGdi()
    {
        var desktop = _desktop!;
        var screen = PInvoke.GetDC(HWND.Null);
        try
        {
            // CAPTUREBLT：分层窗口（菜单、提示、透明窗口）也要截进来。
            PInvoke.BitBlt(desktop.Dc, 0, 0, Width, Height, screen, _x, _y, ROP_CODE.SRCCOPY | ROP_CODE.CAPTUREBLT);
            PInvoke.GdiFlush();
        }
        finally
        {
            PInvoke.ReleaseDC(HWND.Null, screen);
        }
    }

    private void DrawCursor(Surface target)
    {
        var info = new CURSORINFO { cbSize = (uint)sizeof(CURSORINFO) };
        if (!PInvoke.GetCursorInfo(&info) || (info.flags & CURSORINFO_FLAGS.CURSOR_SHOWING) == 0 || info.hCursor.IsNull) return;
        ICONINFO icon;
        if (!PInvoke.GetIconInfo((HICON)info.hCursor.Value, &icon)) return;
        try
        {
            PInvoke.DrawIconEx(target.Dc, info.ptScreenPos.X - _x - (int)icon.xHotspot, info.ptScreenPos.Y - _y - (int)icon.yHotspot,
                (HICON)info.hCursor.Value, 0, 0, 0, HBRUSH.Null, DI_FLAGS.DI_NORMAL);
        }
        finally
        {
            if (!icon.hbmMask.IsNull) PInvoke.DeleteObject(icon.hbmMask);
            if (!icon.hbmColor.IsNull) PInvoke.DeleteObject(icon.hbmColor);
        }
    }

    public void Dispose()
    {
        _duplication?.Dispose();
        _duplication = null;
        _scaled?.Dispose();
        _scaled = null;
        _capture?.Dispose();
        _capture = null;
        _desktop?.Dispose();
        _desktop = null;
    }

    /// <summary>选进内存 DC 的 32 位自上而下 DIB：像素内存直接可读写，也能当 GDI 画布。</summary>
    internal sealed class Surface : IDisposable
    {
        private HBITMAP _bitmap;
        private HGDIOBJ _previous;
        private bool _disposed;

        public Surface(int width, int height)
        {
            Width = width;
            Height = height;
            Dc = PInvoke.CreateCompatibleDC(HDC.Null);
            if (Dc.IsNull)
                throw new InvalidOperationException($"无法创建 {width}x{height} 的内存设备上下文");
            var info = new BITMAPINFO();
            info.bmiHeader.biSize = (uint)sizeof(BITMAPINFOHEADER);
            info.bmiHeader.biWidth = width;
            info.bmiHeader.biHeight = -height; // 负数 = 自上而下
            info.bmiHeader.biPlanes = 1;
            info.bmiHeader.biBitCount = 32;
            info.bmiHeader.biCompression = 0; // BI_RGB
            void* bits;
            _bitmap = PInvoke.CreateDIBSection(Dc, &info, DIB_USAGE.DIB_RGB_COLORS, &bits, HANDLE.Null, 0);
            if (_bitmap.IsNull || bits is null)
            {
                if (!_bitmap.IsNull) PInvoke.DeleteObject(_bitmap);
                _bitmap = default;
                PInvoke.DeleteDC(Dc);
                Dc = default;
                throw new InvalidOperationException($"无法分配 {width}x{height} 的录屏缓冲区");
            }
            Bits = (byte*)bits;
            _previous = PInvoke.SelectObject(Dc, _bitmap);
        }

        public int Width { get; }
        public int Height { get; }
        public int Stride => Width * 4;
        public HDC Dc { get; private set; }
        public byte* Bits { get; private set; }
        public Span<byte> Pixels => Bits is null ? default : new(Bits, Stride * Height);

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            if (!Dc.IsNull)
            {
                if (!_previous.IsNull) PInvoke.SelectObject(Dc, _previous);
                PInvoke.DeleteDC(Dc);
                Dc = default;
            }
            if (!_bitmap.IsNull)
            {
                PInvoke.DeleteObject(_bitmap);
                _bitmap = default;
            }
            _previous = default;
            Bits = null;
        }
    }
}

/// <summary>DXGI 桌面复制：在选区所在显示器所属的显卡上创建设备，每帧只把选区那一块拷到可读纹理里。</summary>
internal sealed unsafe class DesktopDuplication : IDisposable
{
    private const uint DxgiModeRotationIdentity = 1;

    private ID3D11Device* _device;
    private ID3D11DeviceContext* _context;
    private IDXGIOutput1* _output;
    private IDXGIOutputDuplication* _duplication;
    private ID3D11Texture2D* _staging;
    private readonly D3D11_BOX _box;
    private readonly int _width;
    private readonly int _height;

    private DesktopDuplication(ID3D11Device* device, ID3D11DeviceContext* context, IDXGIOutput1* output, D3D11_BOX box, int width, int height)
    {
        _device = device;
        _context = context;
        _output = output;
        _box = box;
        _width = width;
        _height = height;
        try
        {
            Duplicate();
            var description = new D3D11_TEXTURE2D_DESC
            {
                Width = (uint)width,
                Height = (uint)height,
                MipLevels = 1,
                ArraySize = 1,
                Format = DXGI_FORMAT.DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc = new DXGI_SAMPLE_DESC { Count = 1 },
                Usage = D3D11_USAGE.D3D11_USAGE_STAGING,
                CPUAccessFlags = D3D11_CPU_ACCESS_FLAG.D3D11_CPU_ACCESS_READ,
            };
            ID3D11Texture2D* staging;
            _device->CreateTexture2D(&description, null, &staging);
            _staging = staging;
        }
        catch
        {
            MediaFoundation.Release(ref _staging);
            MediaFoundation.Release(ref _duplication);
            throw;
        }
    }

    /// <summary>找到完整包含选区、没有旋转的那块显示器；找不到（跨屏、竖屏）返回 null，由调用方用 GDI。</summary>
    public static DesktopDuplication? TryCreate(int x, int y, int width, int height)
    {
        IDXGIFactory1* factory;
        var factoryId = typeof(IDXGIFactory1).GUID;
        PInvoke.CreateDXGIFactory1(&factoryId, (void**)&factory).ThrowOnFailure();
        try
        {
            for (uint adapterIndex = 0; ; adapterIndex++)
            {
                IDXGIAdapter1* adapter;
                if (factory->EnumAdapters1(adapterIndex, &adapter).Failed) return null;
                try
                {
                    for (uint outputIndex = 0; ; outputIndex++)
                    {
                        IDXGIOutput* output;
                        if (adapter->EnumOutputs(outputIndex, &output).Failed) break;
                        try
                        {
                            var description = output->GetDesc();
                            var bounds = description.DesktopCoordinates;
                            if (!description.AttachedToDesktop || x < bounds.left || y < bounds.top || x + width > bounds.right || y + height > bounds.bottom) continue;
                            if ((uint)description.Rotation is not (0 or DxgiModeRotationIdentity))
                            {
                                Log.Info("录屏区域在旋转过的显示器上，改用 GDI 抓帧");
                                return null;
                            }
                            ID3D11Device* device;
                            ID3D11DeviceContext* context;
                            D3D_FEATURE_LEVEL level;
                            // 必须用这块显示器所属的显卡创建设备（双显卡笔记本上另一块显卡复制不了这块屏）。
                            PInvoke.D3D11CreateDevice((IDXGIAdapter*)adapter, D3D_DRIVER_TYPE.D3D_DRIVER_TYPE_UNKNOWN, HMODULE.Null,
                                D3D11_CREATE_DEVICE_FLAG.D3D11_CREATE_DEVICE_BGRA_SUPPORT, null, 0, PInvoke.D3D11_SDK_VERSION, &device, &level, &context).ThrowOnFailure();
                            IDXGIOutput1* output1;
                            var outputId = typeof(IDXGIOutput1).GUID;
                            if (output->QueryInterface(&outputId, (void**)&output1).Failed)
                            {
                                MediaFoundation.Release(ref context);
                                MediaFoundation.Release(ref device);
                                return null;
                            }
                            var box = new D3D11_BOX
                            {
                                left = (uint)(x - bounds.left), top = (uint)(y - bounds.top), front = 0,
                                right = (uint)(x - bounds.left + width), bottom = (uint)(y - bounds.top + height), back = 1,
                            };
                            try
                            {
                                return new DesktopDuplication(device, context, output1, box, width, height);
                            }
                            catch
                            {
                                MediaFoundation.Release(ref output1);
                                MediaFoundation.Release(ref context);
                                MediaFoundation.Release(ref device);
                                throw;
                            }
                        }
                        finally
                        {
                            MediaFoundation.Release(ref output);
                        }
                    }
                }
                finally
                {
                    MediaFoundation.Release(ref adapter);
                }
            }
        }
        finally
        {
            MediaFoundation.Release(ref factory);
        }
    }

    private void Duplicate()
    {
        MediaFoundation.Release(ref _duplication);
        var description = _output->GetDesc();
        var bounds = description.DesktopCoordinates;
        var outputWidth = bounds.right - bounds.left;
        var outputHeight = bounds.bottom - bounds.top;
        if (!description.AttachedToDesktop
            || (uint)description.Rotation is not (0 or DxgiModeRotationIdentity)
            || outputWidth < (int)_box.right
            || outputHeight < (int)_box.bottom)
        {
            throw new InvalidOperationException("显示器配置已变化，桌面复制不可用");
        }
        IDXGIOutputDuplication* duplication;
        _output->DuplicateOutput((Windows.Win32.System.Com.IUnknown*)_device, &duplication);
        _duplication = duplication;
    }

    /// <summary>有新画面就拷进 <paramref name="target"/>；没有变化时什么都不做（保留上一帧）。</summary>
    public void Capture(byte* target, int stride)
    {
        if (_duplication is null) Duplicate();
        DXGI_OUTDUPL_FRAME_INFO info;
        IDXGIResource* resource = null;
        var result = _duplication->AcquireNextFrame(0, &info, &resource);
        if (result == HRESULT.DXGI_ERROR_WAIT_TIMEOUT) return; // 画面没变
        if (result == HRESULT.DXGI_ERROR_ACCESS_LOST)
        {
            // 分辨率变化、全屏切换等：重新复制，这一帧沿用上一帧。
            MediaFoundation.Release(ref _duplication);
            throw new InvalidOperationException("桌面复制失效（ACCESS_LOST）");
        }
        result.ThrowOnFailure();
        ID3D11Texture2D* texture = null;
        try
        {
            if (info.LastPresentTime == 0) return; // 只有指针动了，画面没变
            var textureId = typeof(ID3D11Texture2D).GUID;
            resource->QueryInterface(&textureId, (void**)&texture).ThrowOnFailure();
            var box = _box;
            _context->CopySubresourceRegion((ID3D11Resource*)_staging, 0, 0, 0, 0, (ID3D11Resource*)texture, 0, &box);
        }
        finally
        {
            MediaFoundation.Release(ref texture);
            MediaFoundation.Release(ref resource);
            _duplication->ReleaseFrame();
        }
        D3D11_MAPPED_SUBRESOURCE mapped;
        _context->Map((ID3D11Resource*)_staging, 0, D3D11_MAP.D3D11_MAP_READ, 0, &mapped);
        try
        {
            var rowBytes = _width * 4;
            var source = (byte*)mapped.pData;
            for (var row = 0; row < _height; row++)
                Buffer.MemoryCopy(source + (long)row * mapped.RowPitch, target + (long)row * stride, rowBytes, rowBytes);
        }
        finally
        {
            _context->Unmap((ID3D11Resource*)_staging, 0);
        }
    }

    public void Dispose()
    {
        MediaFoundation.Release(ref _duplication);
        MediaFoundation.Release(ref _staging);
        MediaFoundation.Release(ref _output);
        MediaFoundation.Release(ref _context);
        MediaFoundation.Release(ref _device);
    }
}
