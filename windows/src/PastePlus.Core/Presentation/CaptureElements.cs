namespace PastePlus.Core.Presentation;

/// <summary>截图开始前记下的子窗口；<see cref="Parent"/> 是同一列表里父窗口的下标，-1 表示直接挂在顶层窗口下。</summary>
public readonly record struct CaptureChildWindow(nint Handle, int Parent, CaptureRegion Bounds);

/// <summary>截图开始前按 Z 序记下的顶层窗口，坐标都是屏幕物理像素。子窗口按 EnumChildWindows 的先序排列，兄弟之间靠上的在前。</summary>
public sealed record CaptureWindowInfo(nint Handle, uint ProcessId, CaptureRegion Bounds, IReadOnlyList<CaptureChildWindow> Children);

/// <summary>无障碍角色的分类，规则与 mac 的 ScreenshotUIElementPolicy 一致，只是角色来自 MSAA。</summary>
public enum CaptureElementKind { Ignored, Preferred, Container, LeafText, Other }

public readonly record struct CaptureElementCandidate(CaptureRegion Bounds, CaptureElementKind Kind);

public enum CaptureSnapTargetKind { Element, Window, FullScreen }

public readonly record struct CaptureSnapTarget(CaptureRegion Region, CaptureSnapTargetKind Kind);

/// <summary>截图悬停吸附：窗口、子窗口、无障碍元素三层的命中与取舍。</summary>
public static class CaptureElementPolicy
{
    public const int MinimumElementSide = 6;
    public const double MaximumWindowAreaRatio = 0.92;
    public const int MaximumParentDepth = 12;
    public const int MaximumHitDepth = 32;
    public const int DefaultSnapDelayMs = 140;
    public const int MinimumSnapDelayMs = 40;
    public const int MaximumSnapDelayMs = 1000;
    public const int SnapDelayStepMs = 20;
    /// <summary>单次识别的时间预算，与 mac 相同。超出后用已拿到的结果。</summary>
    public static readonly TimeSpan Budget = TimeSpan.FromMilliseconds(120);

    public static int ClampSnapDelayMs(int milliseconds) =>
        Math.Clamp(milliseconds, MinimumSnapDelayMs, MaximumSnapDelayMs);

    public static CaptureSnapTarget ResolveTarget(
        CaptureRegion? element,
        CaptureRegion? childWindow,
        CaptureRegion? window,
        CaptureRegion screenBounds)
    {
        if (element is { IsValid: true } e) return new CaptureSnapTarget(e, CaptureSnapTargetKind.Element);
        if (childWindow is { IsValid: true } c) return new CaptureSnapTarget(c, CaptureSnapTargetKind.Element);
        if (window is { IsValid: true } w) return new CaptureSnapTarget(w, CaptureSnapTargetKind.Window);
        return new CaptureSnapTarget(screenBounds, CaptureSnapTargetKind.FullScreen);
    }

    public static double CornerRadius(CaptureSnapTargetKind kind) =>
        kind == CaptureSnapTargetKind.Element ? 2.0 : 0.0;

    public static string KindDisplayName(CaptureSnapTargetKind kind) => kind switch
    {
        CaptureSnapTargetKind.Element => L("元素", "Element"),
        CaptureSnapTargetKind.Window => L("窗口", "Window"),
        _ => L("全屏", "Full Screen"),
    };

    /// <summary>沿最深命中链收集所有可作为吸附结果的子窗口区域（由浅到深，最后一项为最深可用子窗口）。</summary>
    public static IReadOnlyList<CaptureRegion> ChildRegions(CaptureWindowInfo window, double x, double y)
    {
        var regions = new List<CaptureRegion>();
        var current = -1;
        for (var depth = 0; depth < MaximumHitDepth; depth++)
        {
            var next = -1;
            for (var index = current + 1; index < window.Children.Count; index++)
            {
                var child = window.Children[index];
                if (child.Parent == current && Contains(child.Bounds, x, y)) { next = index; break; }
            }
            if (next < 0) break;
            current = next;
            if (Usable(window.Children[next].Bounds, x, y, window.Bounds) is { } usable)
                regions.Add(usable);
        }
        return regions;
    }

    public static bool Contains(CaptureRegion region, double x, double y) =>
        x >= region.X && x < region.X + region.Width && y >= region.Y && y < region.Y + region.Height;

    public static CaptureRegion? Intersect(CaptureRegion a, CaptureRegion b)
    {
        var left = Math.Max(a.X, b.X); var top = Math.Max(a.Y, b.Y);
        var right = Math.Min(a.X + a.Width, b.X + b.Width); var bottom = Math.Min(a.Y + a.Height, b.Y + b.Height);
        return right > left && bottom > top ? new CaptureRegion(left, top, right - left, bottom - top) : null;
    }

    public static bool IsWindowSized(CaptureRegion region, CaptureRegion window) =>
        window.Width <= 0 || window.Height <= 0 || (double)region.Width * region.Height / ((double)window.Width * window.Height) >= MaximumWindowAreaRatio;

    /// <summary>指针下最上层的顶层窗口。</summary>
    public static CaptureWindowInfo? WindowAt(IReadOnlyList<CaptureWindowInfo> windows, double x, double y)
    {
        foreach (var window in windows)
            if (Contains(window.Bounds, x, y)) return window;
        return null;
    }

    /// <summary>
    /// 指针下最深的子窗口：每一层取最靠上、包含指针的那个再往下找。
    /// 返回值是这个子窗口本身（用来做无障碍命中）和它能当作吸附结果的区域（和整窗差不多大、太小的不算）。
    /// </summary>
    public static (nint Handle, CaptureRegion? Region) DeepestChild(CaptureWindowInfo window, double x, double y)
    {
        var current = -1;
        nint handle = 0;
        CaptureRegion? region = null;
        for (var depth = 0; depth < MaximumHitDepth; depth++)
        {
            var next = -1;
            for (var index = current + 1; index < window.Children.Count; index++)
            {
                var child = window.Children[index];
                if (child.Parent == current && Contains(child.Bounds, x, y)) { next = index; break; }
            }
            if (next < 0) break;
            current = next;
            handle = window.Children[next].Handle;
            if (Usable(window.Children[next].Bounds, x, y, window.Bounds) is { } usable) region = usable;
        }
        return (handle, region);
    }

    /// <summary>可以当作吸附结果的区域：裁进窗口后仍包含指针、够大、又不是整窗。</summary>
    public static CaptureRegion? Usable(CaptureRegion bounds, double x, double y, CaptureRegion window)
    {
        if (bounds.Width < MinimumElementSide || bounds.Height < MinimumElementSide || !Contains(bounds, x, y)) return null;
        if (Intersect(bounds, window) is not { } clipped || !clipped.IsValid || !Contains(clipped, x, y)) return null;
        return IsWindowSized(clipped, window) ? null : clipped;
    }

    /// <summary>候选按从深到浅排列：先取可操作控件，再取有语义的元素，再取容器，最后才是纯文字。</summary>
    public static CaptureRegion? PickBest(IReadOnlyList<CaptureElementCandidate> candidates)
    {
        foreach (var candidate in candidates) if (candidate.Kind == CaptureElementKind.Preferred) return candidate.Bounds;
        foreach (var candidate in candidates) if (candidate.Kind == CaptureElementKind.Other) return candidate.Bounds;
        foreach (var candidate in candidates) if (candidate.Kind == CaptureElementKind.Container) return candidate.Bounds;
        return candidates.Count > 0 ? candidates[0].Bounds : null;
    }

    /// <summary>MSAA 角色（ROLE_SYSTEM_*）对应到 mac 的四类 AX 角色。</summary>
    public static CaptureElementKind KindForMsaaRole(int role) => role switch
    {
        // 标题栏、菜单栏、窗口、应用、光标、提示音、空白这类不当作元素。
        0x01 or 0x02 or 0x04 or 0x05 or 0x06 or 0x07 or 0x09 or 0x0E or 0x3B => CaptureElementKind.Ignored,
        // 按钮、勾选框、单选、下拉、链接、图片、菜单项、行 / 单元格 / 列表项 / 树节点、标签页、滑块、输入框等。
        0x0C or 0x1C or 0x1D or 0x1E or 0x22 or 0x24 or 0x25 or 0x28 or 0x2A or 0x2B or 0x2C or 0x2D or 0x2E or 0x2F
            or 0x32 or 0x33 or 0x34 or 0x38 or 0x39 or 0x3A or 0x3E or 0x3F or 0x40 => CaptureElementKind.Preferred,
        // 客户区、弹出菜单、文档、窗格、对话框、分组、工具栏、状态栏、表格、列、列表、树、属性页、标签页组。
        0x0A or 0x0B or 0x0F or 0x10 or 0x12 or 0x14 or 0x16 or 0x17 or 0x18 or 0x1B or 0x21 or 0x23 or 0x26 or 0x3C => CaptureElementKind.Container,
        0x29 => CaptureElementKind.LeafText,
        _ => CaptureElementKind.Other,
    };
}

/// <summary>
/// 截图悬停吸附框的临界阻尼弹簧插值器（与 macOS 一致：response = 0.24s、最长收敛 0.55s）。
/// 解析解支持飞行途中随时切换目标并继承当前速度，无过冲、无帧率漂移。
/// </summary>
public sealed class CaptureSnapMorph
{
    public const double Response = 0.24;
    public const double MaximumSettleSeconds = 0.55;
    private const double Omega = 2.0 * Math.PI / Response;
    private const double PositionEpsilon = 0.25;
    private const double VelocityEpsilon = 1.0;
    private const double RadiusPositionEpsilon = 0.05;
    private const double RadiusVelocityEpsilon = 0.5;

    public readonly record struct Target(double X, double Y, double Width, double Height, double CornerRadius);
    public readonly record struct Sample(double X, double Y, double Width, double Height, double CornerRadius, bool Settled);

    private bool _hasState;
    private bool _settled;
    private double _startTime;
    private Target _target;
    private double _x0, _y0, _w0, _h0, _r0;
    private double _vx0, _vy0, _vw0, _vh0, _vr0;

    public bool HasState => _hasState;
    public bool IsSettled => _settled;

    public Sample SetTarget(Target target, double nowSeconds, bool animationsEnabled)
    {
        if (!double.IsFinite(nowSeconds)) nowSeconds = 0;
        if (!animationsEnabled || !_hasState)
        {
            _hasState = true;
            _settled = true;
            _startTime = nowSeconds;
            _target = target;
            _x0 = _y0 = _w0 = _h0 = _r0 = 0;
            _vx0 = _vy0 = _vw0 = _vh0 = _vr0 = 0;
            return new Sample(target.X, target.Y, Math.Max(1.0, target.Width), Math.Max(1.0, target.Height), Math.Max(0.0, target.CornerRadius), Settled: true);
        }

        if (TargetsEqual(_target, target))
        {
            return Evaluate(nowSeconds) ?? new Sample(target.X, target.Y, Math.Max(1.0, target.Width), Math.Max(1.0, target.Height), Math.Max(0.0, target.CornerRadius), Settled: true);
        }

        var dt = Math.Max(0.0, nowSeconds - _startTime);
        var (cx, cvx) = Step(_target.X, _x0, _vx0, dt);
        var (cy, cvy) = Step(_target.Y, _y0, _vy0, dt);
        var (cw, cvw) = Step(_target.Width, _w0, _vw0, dt);
        var (ch, cvh) = Step(_target.Height, _h0, _vh0, dt);
        var (cr, cvr) = Step(_target.CornerRadius, _r0, _vr0, dt);

        _startTime = nowSeconds;
        _target = target;
        _x0 = cx - target.X; _vx0 = cvx;
        _y0 = cy - target.Y; _vy0 = cvy;
        _w0 = cw - target.Width; _vw0 = cvw;
        _h0 = ch - target.Height; _vh0 = cvh;
        _r0 = cr - target.CornerRadius; _vr0 = cvr;
        _settled = IsClose(_x0, _vx0, PositionEpsilon, VelocityEpsilon)
            && IsClose(_y0, _vy0, PositionEpsilon, VelocityEpsilon)
            && IsClose(_w0, _vw0, PositionEpsilon, VelocityEpsilon)
            && IsClose(_h0, _vh0, PositionEpsilon, VelocityEpsilon)
            && IsClose(_r0, _vr0, RadiusPositionEpsilon, RadiusVelocityEpsilon);

        if (_settled)
        {
            _x0 = _y0 = _w0 = _h0 = _r0 = 0;
            _vx0 = _vy0 = _vw0 = _vh0 = _vr0 = 0;
            return new Sample(target.X, target.Y, Math.Max(1.0, target.Width), Math.Max(1.0, target.Height), Math.Max(0.0, target.CornerRadius), Settled: true);
        }

        return new Sample(cx, cy, Math.Max(1.0, cw), Math.Max(1.0, ch), Math.Max(0.0, cr), Settled: false);
    }

    public Sample? Evaluate(double nowSeconds)
    {
        if (!_hasState) return null;
        if (_settled)
        {
            return new Sample(_target.X, _target.Y, Math.Max(1.0, _target.Width), Math.Max(1.0, _target.Height), Math.Max(0.0, _target.CornerRadius), Settled: true);
        }

        var dt = double.IsFinite(nowSeconds) ? Math.Max(0.0, nowSeconds - _startTime) : MaximumSettleSeconds;
        var (x, vx) = Step(_target.X, _x0, _vx0, dt);
        var (y, vy) = Step(_target.Y, _y0, _vy0, dt);
        var (w, vw) = Step(_target.Width, _w0, _vw0, dt);
        var (h, vh) = Step(_target.Height, _h0, _vh0, dt);
        var (r, vr) = Step(_target.CornerRadius, _r0, _vr0, dt);

        var settled = dt >= MaximumSettleSeconds
            || (IsClose(x - _target.X, vx, PositionEpsilon, VelocityEpsilon)
                && IsClose(y - _target.Y, vy, PositionEpsilon, VelocityEpsilon)
                && IsClose(w - _target.Width, vw, PositionEpsilon, VelocityEpsilon)
                && IsClose(h - _target.Height, vh, PositionEpsilon, VelocityEpsilon)
                && IsClose(r - _target.CornerRadius, vr, RadiusPositionEpsilon, RadiusVelocityEpsilon));

        if (settled)
        {
            _settled = true;
            _x0 = _y0 = _w0 = _h0 = _r0 = 0;
            _vx0 = _vy0 = _vw0 = _vh0 = _vr0 = 0;
            return new Sample(_target.X, _target.Y, Math.Max(1.0, _target.Width), Math.Max(1.0, _target.Height), Math.Max(0.0, _target.CornerRadius), Settled: true);
        }

        return new Sample(x, y, Math.Max(1.0, w), Math.Max(1.0, h), Math.Max(0.0, r), Settled: false);
    }

    public void Reset()
    {
        _hasState = false;
        _settled = false;
        _startTime = 0;
        _target = default;
        _x0 = _y0 = _w0 = _h0 = _r0 = 0;
        _vx0 = _vy0 = _vw0 = _vh0 = _vr0 = 0;
    }

    private static (double Position, double Velocity) Step(double target, double d0, double v0, double dt)
    {
        var decay = Math.Exp(-Omega * dt);
        var b = v0 + Omega * d0;
        var pos = target + (d0 + b * dt) * decay;
        var vel = (v0 - Omega * b * dt) * decay;
        return (pos, vel);
    }

    private static bool IsClose(double delta, double velocity, double posEps, double velEps) =>
        Math.Abs(delta) <= posEps && Math.Abs(velocity) <= velEps;

    private static bool TargetsEqual(Target a, Target b) =>
        Math.Abs(a.X - b.X) < 0.001
        && Math.Abs(a.Y - b.Y) < 0.001
        && Math.Abs(a.Width - b.Width) < 0.001
        && Math.Abs(a.Height - b.Height) < 0.001
        && Math.Abs(a.CornerRadius - b.CornerRadius) < 0.001;
}

/// <summary>
/// 截图悬停时的吸附层级栈（由小到大：元素 → 父容器/子窗口 → 窗口 → 全屏），支持滚轮逐级放大或缩小范围。
/// </summary>
public sealed class CaptureSnapHierarchy
{
    public static CaptureSnapHierarchy Empty { get; } = new([], 0);

    public IReadOnlyList<CaptureSnapTarget> Levels { get; }
    public int SelectedIndex { get; private set; }
    public int Count => Levels.Count;
    public CaptureSnapTarget? Current => SelectedIndex >= 0 && SelectedIndex < Levels.Count ? Levels[SelectedIndex] : null;

    private CaptureSnapHierarchy(IReadOnlyList<CaptureSnapTarget> levels, int selectedIndex)
    {
        Levels = levels;
        SelectedIndex = levels.Count == 0 ? 0 : Math.Clamp(selectedIndex, 0, levels.Count - 1);
    }

    private readonly record struct Entry(CaptureSnapTarget Target, bool IsPreferredKind, bool MatchesPreferred);

    public static CaptureSnapHierarchy Build(
        IReadOnlyList<CaptureElementCandidate> candidates,
        CaptureRegion? preferred,
        IReadOnlyList<CaptureRegion> childWindows,
        CaptureRegion? windowBounds,
        CaptureRegion screenBounds)
    {
        var clippedScreen = screenBounds.IsValid ? screenBounds : (CaptureRegion?)null;
        CaptureRegion? Clip(CaptureRegion? region, bool clipToWindow)
        {
            if (region is not { IsValid: true } r) return null;
            if (clipToWindow && windowBounds is { IsValid: true } w)
            {
                if (CaptureElementPolicy.Intersect(r, w) is not { IsValid: true } cw) return null;
                r = cw;
            }
            if (clippedScreen is { } s)
            {
                if (CaptureElementPolicy.Intersect(r, s) is not { IsValid: true } cs) return null;
                r = cs;
            }
            return r;
        }

        var clippedPreferred = Clip(preferred, clipToWindow: true);
        var clippedWindow = Clip(windowBounds, clipToWindow: false);
        var entries = new List<Entry>();

        if (candidates is not null)
        {
            foreach (var candidate in candidates)
            {
                if (Clip(candidate.Bounds, clipToWindow: true) is not { } clipped) continue;
                var isPrefMatch = clippedPreferred is { } p && clipped == p;
                entries.Add(new Entry(
                    new CaptureSnapTarget(clipped, CaptureSnapTargetKind.Element),
                    candidate.Kind == CaptureElementKind.Preferred,
                    isPrefMatch));
            }
        }

        CaptureRegion? deepestChild = null;
        if (childWindows is not null)
        {
            foreach (var child in childWindows)
            {
                if (Clip(child, clipToWindow: true) is not { } clipped) continue;
                deepestChild = clipped;
                var isPrefMatch = clippedPreferred is { } p && clipped == p;
                entries.Add(new Entry(
                    new CaptureSnapTarget(clipped, CaptureSnapTargetKind.Element),
                    IsPreferredKind: false,
                    MatchesPreferred: isPrefMatch));
            }
        }

        if (clippedPreferred is { } pref && !entries.Any(e => e.MatchesPreferred))
        {
            entries.Add(new Entry(
                new CaptureSnapTarget(pref, CaptureSnapTargetKind.Element),
                IsPreferredKind: true,
                MatchesPreferred: true));
        }

        entries.Sort((a, b) =>
        {
            var areaCompare = Area(a.Target.Region).CompareTo(Area(b.Target.Region));
            if (areaCompare != 0) return areaCompare;
            var perimCompare = Perimeter(a.Target.Region).CompareTo(Perimeter(b.Target.Region));
            if (perimCompare != 0) return perimCompare;
            var prefMatchCompare = b.MatchesPreferred.CompareTo(a.MatchesPreferred);
            if (prefMatchCompare != 0) return prefMatchCompare;
            return b.IsPreferredKind.CompareTo(a.IsPreferredKind);
        });

        if (clippedWindow is { } win)
            entries.Add(new Entry(new CaptureSnapTarget(win, CaptureSnapTargetKind.Window), false, false));
        if (clippedScreen is { } scr)
            entries.Add(new Entry(new CaptureSnapTarget(scr, CaptureSnapTargetKind.FullScreen), false, false));

        var deduped = new List<Entry>(entries.Count);
        foreach (var item in entries)
        {
            var merged = false;
            for (var index = deduped.Count - 1; index >= 0; index--)
            {
                if (!IsVisuallyDuplicate(deduped[index].Target.Region, item.Target.Region)) continue;
                deduped[index] = ChoosePreferred(deduped[index], item);
                merged = true;
                break;
            }
            if (!merged) deduped.Add(item);
        }

        if (deduped.Count == 0) return Empty;

        var levels = new CaptureSnapTarget[deduped.Count];
        for (var i = 0; i < deduped.Count; i++) levels[i] = deduped[i].Target;

        var selected = levels.Length - 1;
        if (clippedPreferred is { } prefTarget)
        {
            var idx = FindBestMatch(levels, prefTarget);
            if (idx >= 0) selected = idx;
        }
        else if (deepestChild is { } childTarget)
        {
            var idx = FindBestMatch(levels, childTarget);
            if (idx >= 0) selected = idx;
        }
        else
        {
            for (var i = 0; i < levels.Length; i++)
            {
                if (levels[i].Kind == CaptureSnapTargetKind.Window) { selected = i; break; }
            }
        }

        return new CaptureSnapHierarchy(levels, selected);
    }

    public bool Step(int delta)
    {
        if (Levels.Count == 0 || delta == 0) return false;
        var next = Math.Clamp(SelectedIndex + delta, 0, Levels.Count - 1);
        if (next == SelectedIndex) return false;
        SelectedIndex = next;
        return true;
    }

    private static long Area(CaptureRegion region) => (long)region.Width * region.Height;
    private static long Perimeter(CaptureRegion region) => (long)region.Width + region.Height;

    private static bool IsVisuallyDuplicate(CaptureRegion first, CaptureRegion second)
    {
        var (a, b) = Area(first) <= Area(second) ? (first, second) : (second, first);
        var maxEdgeDiff = Math.Max(
            Math.Max(Math.Abs(a.X - b.X), Math.Abs(a.Y - b.Y)),
            Math.Max(Math.Abs((a.X + a.Width) - (b.X + b.Width)), Math.Abs((a.Y + a.Height) - (b.Y + b.Height))));
        if (maxEdgeDiff <= 4) return true;
        var inside = a.X >= b.X - 2 && a.Y >= b.Y - 2 && a.X + a.Width <= b.X + b.Width + 2 && a.Y + a.Height <= b.Y + b.Height + 2;
        if (!inside) return false;
        var bArea = Area(b);
        return bArea > 0 && Area(a) / (double)bArea >= 0.94;
    }

    private static Entry ChoosePreferred(Entry existing, Entry incoming)
    {
        // FullScreen > Window > preferred Element > outer Element
        var existingRank = KindRank(existing.Target.Kind);
        var incomingRank = KindRank(incoming.Target.Kind);
        if (incomingRank != existingRank) return incomingRank > existingRank ? incoming : existing;
        if (existing.MatchesPreferred != incoming.MatchesPreferred) return incoming.MatchesPreferred ? incoming : existing;
        return Area(incoming.Target.Region) >= Area(existing.Target.Region) ? incoming : existing;
    }

    private static int KindRank(CaptureSnapTargetKind kind) => kind switch
    {
        CaptureSnapTargetKind.FullScreen => 2,
        CaptureSnapTargetKind.Window => 1,
        _ => 0,
    };

    private static int FindBestMatch(CaptureSnapTarget[] levels, CaptureRegion target)
    {
        for (var i = 0; i < levels.Length; i++)
            if (levels[i].Region == target) return i;
        for (var i = 0; i < levels.Length; i++)
            if (IsVisuallyDuplicate(levels[i].Region, target)) return i;
        return -1;
    }
}

/// <summary>
/// 滚轮切换吸附层级的步进累加器（每 120 刻度切 1 级，单次最多 2 级，停顿超过 0.25s 或反向时清零）。
/// </summary>
public sealed class CaptureSnapScrollAccumulator
{
    public const double Threshold = 120.0;
    public const double ResetIdleSeconds = 0.25;

    private double _accumulated;
    private double _lastEventSeconds = double.NegativeInfinity;

    public int Consume(int wheelDelta, double nowSeconds)
    {
        if (wheelDelta == 0) return 0;
        if (!double.IsFinite(nowSeconds)) nowSeconds = 0;
        if (nowSeconds - _lastEventSeconds > ResetIdleSeconds || (_accumulated != 0 && Math.Sign(wheelDelta) != Math.Sign(_accumulated)))
            _accumulated = 0;
        _lastEventSeconds = nowSeconds;
        _accumulated += wheelDelta;
        var steps = Math.Clamp((int)(_accumulated / Threshold), -2, 2);
        if (steps != 0) _accumulated -= steps * Threshold;
        return steps;
    }

    public void Reset()
    {
        _accumulated = 0;
        _lastEventSeconds = double.NegativeInfinity;
    }
}
