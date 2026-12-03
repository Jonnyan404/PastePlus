using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Hosting;
using Windows.UI;

namespace PastePlus.App.Views;

/// <summary>
/// 圆角矩形的投影。WinUI 用纯代码给圆角元素加阴影没有现成写法，这里在宿主元素下挂一个 LayerVisual：
/// 里面画一块与元素同形的圆角底板，再由 DropShadow 按底板的轮廓投影。
/// 底板颜色要与上层元素的底色相同，被元素盖住后只露出阴影。
/// 不要把 LayerVisual 放大到元素外面（想给模糊留余量）：实测整个 LayerVisual 范围会被画成一块深色矩形。
/// 透明分层窗口（晾衣架等）里也会出现深色块，那里不用这个阴影。
/// </summary>
internal sealed class RoundedShadow
{
    private readonly Compositor _compositor;
    private readonly CompositionRoundedRectangleGeometry _geometry;
    private readonly CompositionSpriteShape _shape;
    private readonly DropShadow _shadow;
    private CompositionColorBrush? _fillBrush;

    public RoundedShadow(FrameworkElement host, float cornerRadius)
    {
        _compositor = ElementCompositionPreview.GetElementVisual(host).Compositor;
        _geometry = _compositor.CreateRoundedRectangleGeometry();
        _geometry.CornerRadius = new Vector2(cornerRadius);
        _shape = _compositor.CreateSpriteShape(_geometry);
        var shapes = _compositor.CreateShapeVisual();
        shapes.RelativeSizeAdjustment = Vector2.One;
        shapes.Shapes.Add(_shape);
        var layer = _compositor.CreateLayerVisual();
        layer.RelativeSizeAdjustment = Vector2.One;
        layer.Children.InsertAtTop(shapes);
        _shadow = _compositor.CreateDropShadow();
        layer.Shadow = _shadow;
        ElementCompositionPreview.SetElementChildVisual(host, layer);

        if (!double.IsNaN(host.Width) && !double.IsNaN(host.Height)) Resize(host.Width, host.Height);
        host.SizeChanged += (_, e) => Resize(e.NewSize.Width, e.NewSize.Height);
    }

    /// <param name="radius">模糊半径（DIP），与 mac 版 shadow(radius:) 的取值对应。</param>
    public void Update(Color fill, double radius, double opacity, double offsetY, Color? shadowColor = null, double offsetX = 0)
    {
        var previous = _fillBrush;
        if (opacity <= 0)
        {
            _fillBrush = null;
            _shape.FillBrush = null;
            previous?.Dispose();
            _shadow.Opacity = 0;
            _shadow.BlurRadius = 0;
            _shadow.Offset = Vector3.Zero;
            return;
        }
        _fillBrush = _compositor.CreateColorBrush(fill);
        _shape.FillBrush = _fillBrush;
        previous?.Dispose();
        // SwiftUI 的 shadow radius 接近高斯模糊的标准差，DropShadow 的 BlurRadius 是模糊范围，取两倍才相近。
        _shadow.Opacity = 1;
        _shadow.BlurRadius = (float)(radius * 2);
        var color = shadowColor ?? Color.FromArgb(0xFF, 0, 0, 0);
        _shadow.Color = Color.FromArgb((byte)Math.Round(Math.Clamp(opacity, 0, 1) * 255), color.R, color.G, color.B);
        _shadow.Offset = new Vector3((float)offsetX, (float)offsetY, 0);
    }

    private void Resize(double width, double height) => _geometry.Size = new Vector2((float)width, (float)height);
}
