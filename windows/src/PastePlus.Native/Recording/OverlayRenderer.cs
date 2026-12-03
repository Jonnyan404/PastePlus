using PastePlus.Core.Recording;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Graphics.Gdi;

namespace PastePlus.Native.Recording;

/// <summary>
/// 把点击波纹和按键提示画到输出帧上（mac ScreenRecordCompositor.drawOverlays）：
/// 波纹按选区逻辑像素换算到输出像素，左键用强调色实线、右键白色虚线，中间一点淡淡的填充；
/// 按键标签贴在左下角，深色圆角底、白色等宽字。
/// </summary>
internal sealed unsafe class OverlayRenderer : IDisposable
{
    private readonly byte _accentR, _accentG, _accentB;
    private HFONT _font;
    private int _fontSize;

    /// <param name="accent">强调色 0xRRGGBB。</param>
    public OverlayRenderer(uint accent)
    {
        _accentR = (byte)(accent >> 16);
        _accentG = (byte)(accent >> 8);
        _accentB = (byte)accent;
    }

    /// <summary>
    /// 在 <paramref name="surface"/> 上画叠加层。<paramref name="pointsWidth"/> / <paramref name="pointsHeight"/> 是选区的逻辑尺寸；
    /// <paramref name="mapPoint"/> 把选区逻辑坐标映射到输出像素（自动运镜时随镜头移动），为 null 时按比例直接缩放。
    /// </summary>
    public void Draw(ScreenGrabber.Surface surface, double pointsWidth, double pointsHeight,
        IReadOnlyList<(RecordingClickPulse Pulse, double Progress)> pulses, IReadOnlyList<(RecordingKeyChip Chip, double Opacity)> keys,
        Func<double, double, (double X, double Y)>? mapPoint = null)
    {
        if (pulses.Count == 0 && keys.Count == 0) return;
        var scaleX = surface.Width / Math.Max(pointsWidth, 1);
        var scaleY = surface.Height / Math.Max(pointsHeight, 1);
        var average = (scaleX + scaleY) / 2;
        var canvas = new FrameCanvas(surface.Pixels, surface.Width, surface.Height, surface.Stride);

        foreach (var (pulse, progress) in pulses)
        {
            var (x, y) = mapPoint?.Invoke(pulse.X, pulse.Y) ?? (pulse.X * scaleX, pulse.Y * scaleY);
            var radius = RecordingClickPulse.RingRadius(progress) * average;
            var opacity = RecordingClickPulse.RingOpacity(progress);
            var lineWidth = Math.Max(2, 2.5 * average);
            if (pulse.Button == RecordingMouseButton.Left)
                canvas.StrokeCircle(x, y, radius, lineWidth, _accentR, _accentG, _accentB, opacity);
            else
                canvas.StrokeCircle(x, y, radius, lineWidth, 255, 255, 255, opacity * 0.85, dash: (4 * average, 3 * average));
            canvas.FillCircle(x, y, radius * 0.35, _accentR, _accentG, _accentB, opacity * 0.25);
        }

        if (keys.Count == 0) return;
        var layout = RecordingKeyHud.Layout(pointsWidth, pointsHeight);
        var chipHeight = layout.ChipHeight * average;
        var fontSize = (int)Math.Round(Math.Clamp(chipHeight * 0.55, 11, 18));
        EnsureFont(fontSize);
        var padX = 8 * average;
        var padY = 4 * average;
        var cursorX = layout.OriginX * scaleX;
        var bottom = surface.Height - layout.OriginYFromBottom * scaleY;
        var previous = PInvoke.SelectObject(surface.Dc, _font);
        PInvoke.SetBkMode(surface.Dc, BACKGROUND_MODE.TRANSPARENT);
        try
        {
            // 先把全部圆角底框直接画到 DIB，再统一用 GDI 画文字并做一次 GdiFlush，避免 GDI 批处理与直接内存写交错。
            var pendingText = new List<(string Label, double Opacity, int X, int Y)>(keys.Count);
            foreach (var (chip, opacity) in keys)
            {
                SIZE size = default;
                fixed (char* text = chip.Label)
                {
                    if (!PInvoke.GetTextExtentPoint32W(surface.Dc, text, chip.Label.Length, &size)) continue;
                }
                var width = size.Width + padX * 2;
                var height = size.Height + padY * 2;
                var top = bottom - height;
                canvas.FillRoundedRect(cursorX, top, width, height, Math.Min(8, height / 2), 20, 20, 20, 0.78 * opacity,
                    stroke: (255, 255, 255, 0.18 * opacity));
                pendingText.Add((chip.Label, opacity, (int)Math.Round(cursorX + padX), (int)Math.Round(top + padY)));
                cursorX += width + layout.Spacing * average;
            }
            foreach (var (label, opacity, textX, textY) in pendingText)
            {
                // GDI 文字没有透明度：深色底上按不透明度把白色往底色混，效果等同淡出。
                var shade = (byte)Math.Round(20 + (255 - 20) * opacity);
                PInvoke.SetTextColor(surface.Dc, new COLORREF((uint)(shade | shade << 8 | shade << 16)));
                fixed (char* text = label)
                    PInvoke.ExtTextOut(surface.Dc, textX, textY, 0, null, text, (uint)label.Length, null);
            }
        }
        finally
        {
            PInvoke.SelectObject(surface.Dc, previous);
            PInvoke.GdiFlush();
        }
    }

    private void EnsureFont(int size)
    {
        if (!_font.IsNull && _fontSize == size) return;
        if (!_font.IsNull) PInvoke.DeleteObject(_font);
        var font = new LOGFONTW
        {
            lfHeight = -size,
            lfWeight = 700,
            lfCharSet = FONT_CHARSET.DEFAULT_CHARSET,
            lfQuality = FONT_QUALITY.ANTIALIASED_QUALITY, // 灰度抗锯齿：ClearType 的彩边会被编码器放大
            lfPitchAndFamily = 1 | 0x30, // FIXED_PITCH | FF_MODERN
        };
        "Consolas".AsSpan().CopyTo(font.lfFaceName.AsSpan());
        _font = PInvoke.CreateFontIndirect(&font);
        _fontSize = size;
    }

    public void Dispose()
    {
        if (!_font.IsNull) PInvoke.DeleteObject(_font);
        _font = default;
    }
}
