using System.Numerics;
using Microsoft.UI.Composition;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using PastePlus.Core.Presentation;
using Windows.UI;
using L = PastePlus.Core.Presentation.ClotheslineLayout;

namespace PastePlus.App.Views;

/// <summary>
/// 晾衣架上的一格，对应 mac 版 ClotheslineSlotView + ClotheslineHangingCard + ClotheslinePeg：
/// 木夹子骑在横杆上夹住卡片顶部，卡片以夹点为轴、按记录 ID 固定的小角度歪着挂。
/// 悬停或选中时摆正；悬停放大 4%；选中时夹子换成强调色、阴影加重。
/// 旋转和缩放用 Composition 的弹簧动画，新动画会从当前位置接着走，不会跳。
/// </summary>
internal sealed class ClotheslineSlot : IDisposable
{
    /// <summary>组的原点是横杆中线：夹子和卡片绕它摆动。</summary>
    private const double GroupTop = L.RodInset + L.RodThickness / 2;
    /// <summary>横杆中线到卡片顶部的距离。</summary>
    private const double CardOffset = L.RodThickness / 2 + L.HangGap;
    private const double PegWidth = 13;
    private const double PegHeight = 32;
    /// <summary>夹子顶端高出横杆中线的距离。</summary>
    private const double PegOverhang = 9;

    private static readonly Color WoodLight = Color.FromArgb(0xFF, 232, 194, 138);
    private static readonly Color WoodDark = Color.FromArgb(0xFF, 189, 138, 82);

    private readonly Palette _palette;
    private readonly Visual _group;
    private readonly Border _peg;
    private readonly uint _seed;
    private readonly double _restingAngle;
    private readonly bool _animate;
    private UiTimer? _introTimer;
    private bool _settled;
    private bool _hover;
    private bool _pressed;
    private bool _selected;
    private bool _checked;
    /// <summary>移除节点后的指针事件不能重新启动动画。</summary>
    private bool _disposed;

    public ClotheslineSlot(IPanelCard card, Palette palette, bool playIntro, bool animate, Color? stackTint = null)
    {
        Card = card;
        _palette = palette;
        _animate = animate;
        _seed = L.Seed(card.Id);
        _restingAngle = L.RestingAngle(_seed);

        card.Element.Margin = new Thickness(0, CardOffset, 0, 0);
        card.Element.VerticalAlignment = VerticalAlignment.Top;
        _peg = Peg();
        var group = new Grid
        {
            Width = L.CardWidth,
            Height = CardOffset + L.CardHeight,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, GroupTop, 0, 0),
        };
        if (stackTint is { } tint)
        {
            AddStackSheets(group, palette, tint);
        }
        group.Children.Add(card.Element);
        group.Children.Add(_peg);
        Element = new Grid { Width = L.CardPitch, Height = L.RailHeight };
        Element.Children.Add(group);

        _group = ElementCompositionPreview.GetElementVisual(group);
        _group.CenterPoint = new Vector3((float)(L.CardWidth / 2), 0, 0);

        card.Element.PointerEntered += (_, _) => SetHover(true);
        card.Element.PointerExited += (_, _) => { SetPressed(false); SetHover(false); };
        card.Element.PointerPressed += (_, _) => SetPressed(true);
        card.Element.PointerReleased += (_, _) => SetPressed(false);
        card.Element.PointerCaptureLost += (_, _) => SetPressed(false);

        Paint();
        if (playIntro) PlayIntro();
        else
        {
            _settled = true;
            _group.RotationAngleInDegrees = (float)TargetAngle;
        }
    }

    /// <summary>
    /// 入场：先偏到一侧，按种子错开一小段时间后晃回静止角度，整排卡片先后落下。
    /// 面板重开时复用已有的格子，也从这里重新播放一次。
    /// </summary>
    public void PlayIntro()
    {
        _introTimer?.Dispose();
        _introTimer = null;
        // 面板收起时指针可能还停在卡片上（收不到 PointerExited），复用前清掉悬停 / 按下状态。
        if (_hover || _pressed)
        {
            _hover = false;
            _pressed = false;
            Scale();
        }
        if (!_animate)
        {
            _settled = true;
            _group.RotationAngleInDegrees = (float)TargetAngle;
            return;
        }
        _settled = false;
        _group.StopAnimation("RotationAngleInDegrees");
        _group.RotationAngleInDegrees = (float)(_restingAngle + L.IntroKick(_seed));
        _introTimer = new UiTimer(DispatcherQueue.GetForCurrentThread(), L.IntroDelay(_seed), () =>
        {
            _introTimer?.Dispose();
            _introTimer = null;
            _settled = true;
            Rotate(TargetAngle, response: 0.5, damping: 0.5);
        });
        _introTimer.Start();
    }

    public IPanelCard Card { get; }

    public Grid Element { get; }

    public void SetSelected(bool selected)
    {
        if (_selected == selected) return;
        _selected = selected;
        Card.SetSelected(selected);
        Paint();
        Rotate(TargetAngle, response: 0.26, damping: 0.72);
    }

    public void SetChecked(bool isChecked)
    {
        if (_checked == isChecked) return;
        _checked = isChecked;
        Paint();
    }

    /// <summary>拖拽中被拎起的卡片变淡，表示它正在被拖走。</summary>
    public void SetLifted(bool lifted) => Element.Opacity = lifted ? 0.35 : 1;

    /// <summary>拖拽等场景下指针可能离开窗口而收不到 PointerExited，主动清除悬停和按下态并恢复角度与缩放。</summary>
    public void ClearPointerState()
    {
        if (!_hover && !_pressed) return;
        _hover = false;
        _pressed = false;
        if (_settled) Rotate(TargetAngle, response: 0.26, damping: 0.72);
        Scale();
    }

    /// <summary>用户点了卡片：入场摆动立刻收住，临界阻尼，很快停稳且不回弹。</summary>
    public void CutIntro()
    {
        if (_settled) return;
        _introTimer?.Dispose();
        _introTimer = null;
        _settled = true;
        Rotate(TargetAngle, response: 0.2, damping: 1);
    }

    /// <summary>悬停和选中时卡片摆正，其余时候保持各自的随性角度；入场还没落定时保持偏转。</summary>
    private double TargetAngle => !_settled ? _restingAngle + L.IntroKick(_seed)
        : _hover || _selected ? _restingAngle * 0.15
        : _restingAngle;

    /// <summary>移出可视树前退订入场回调并停止合成动画。</summary>
    public void Dispose()
    {
        _disposed = true;
        _introTimer?.Dispose();
        _introTimer = null;
        _group.StopAnimation("RotationAngleInDegrees");
        _group.StopAnimation("Scale");
    }

    private void SetHover(bool hover)
    {
        if (_hover == hover) return;
        _hover = hover;
        if (!_settled) return;
        Rotate(TargetAngle, response: 0.26, damping: 0.72);
        Scale();
    }

    private void SetPressed(bool pressed)
    {
        if (_pressed == pressed) return;
        _pressed = pressed;
        Scale();
    }

    private void Paint()
    {
        var active = _selected || _checked;
        _peg.Background = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0.5),
            EndPoint = new Windows.Foundation.Point(1, 0.5),
            GradientStops =
            {
                new GradientStop { Color = active ? _palette.Accent : WoodLight, Offset = 0 },
                new GradientStop { Color = active ? Palette.Alpha(_palette.Accent, 0.72) : WoodDark, Offset = 1 },
            },
        };
        // 与 mac 不同：晾衣架卡片不画阴影。透明分层窗口里合成阴影会画成深色矩形块，
        // 之前的不透明窗口里又会被窗口边界截断（用户反馈）；卡片本身有描边，选中靠夹子变色和强调色描边区分。
    }

    /// <summary>收藏夹卡片后面错开露出的两张纸（无阴影，与晾衣架透明窗口规则一致）。</summary>
    private static void AddStackSheets(Grid group, Palette palette, Color tint)
    {
        Border Sheet(double width, double tx, double ty, float angleDeg, double borderOpacity)
        {
            var sheet = new Border
            {
                Width = width,
                Height = L.CardHeight,
                Margin = new Thickness(0, CardOffset, 0, 0),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Top,
                CornerRadius = new CornerRadius(palette.HangingCardCorner),
                Background = Palette.CardSurfaceBrush(palette, selected: false),
                BorderBrush = Palette.Brush(tint, borderOpacity),
                BorderThickness = new Thickness(1),
                IsHitTestVisible = false,
            };
            var visual = ElementCompositionPreview.GetElementVisual(sheet);
            visual.CenterPoint = new Vector3((float)(width / 2), 0, 0);
            visual.Offset = new Vector3((float)tx, (float)ty, 0);
            visual.RotationAngleInDegrees = angleDeg;
            return sheet;
        }
        group.Children.Add(Sheet(L.CardWidth - 14, 7, 8, 3f, 0.35));
        group.Children.Add(Sheet(L.CardWidth - 6, -4, 4, -2f, 0.50));
    }

    private void Rotate(double angle, double response, double damping)
    {
        if (_disposed) return;
        if (!_animate)
        {
            _group.RotationAngleInDegrees = (float)angle;
            return;
        }
        var spring = _group.Compositor.CreateSpringScalarAnimation();
        spring.FinalValue = (float)angle;
        spring.DampingRatio = (float)damping;
        spring.Period = SpringPeriod(response);
        _group.StartAnimation("RotationAngleInDegrees", spring);
    }

    private void Scale()
    {
        if (_disposed) return;
        var scale = (float)(_pressed ? 0.985 : _hover ? 1.04 : 1);
        if (!_animate)
        {
            _group.Scale = new Vector3(scale, scale, 1);
            return;
        }
        var spring = _group.Compositor.CreateSpringVector3Animation();
        spring.FinalValue = new Vector3(scale, scale, 1);
        spring.DampingRatio = 0.72f;
        spring.Period = SpringPeriod(0.26);
        _group.StartAnimation("Scale", spring);
    }

    /// <summary>SwiftUI 的 response 是无阻尼振荡一周的时间；Composition 弹簧的 Period 对应角频率的倒数。</summary>
    private static TimeSpan SpringPeriod(double response) => TimeSpan.FromSeconds(response / (2 * Math.PI));

    /// <summary>木夹子：13×32，顶端露出横杆，下颚夹住卡片；中间一道缝，上部一个弹簧圈。</summary>
    private static Border Peg()
    {
        var slit = new Rectangle
        {
            Width = 1,
            Height = 14,
            Fill = Palette.Brush(Color.FromArgb(77, 0, 0, 0)),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, PegHeight / 2 + 9 - 7, 0, 0),
        };
        var spring = new Ellipse
        {
            Width = 6,
            Height = 6,
            Stroke = Palette.Brush(Color.FromArgb(0xFF, 77, 77, 77)),
            StrokeThickness = 1.3,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, PegHeight / 2 - 3 - 3, 0, 0),
        };
        var content = new Grid();
        content.Children.Add(slit);
        content.Children.Add(spring);
        return new Border
        {
            Width = PegWidth,
            Height = PegHeight,
            CornerRadius = new CornerRadius(3),
            BorderBrush = Palette.Brush(Color.FromArgb(77, 0, 0, 0)),
            BorderThickness = new Thickness(0.5),
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top,
            Margin = new Thickness(0, -PegOverhang, 0, 0),
            IsHitTestVisible = false,
            Child = content,
        };
    }
}
