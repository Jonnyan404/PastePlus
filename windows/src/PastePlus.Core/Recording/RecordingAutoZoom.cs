namespace PastePlus.Core.Recording;

// 录屏自动运镜：逐项移植 mac ScreenRecordAutoZoom（PastePlusCore/ScreenRecordAutoZoom.swift）。
// 录完以后按点击、拖动、滚动、打字规划“镜头”，再按帧生成相机轨迹，导出时按轨迹裁剪放大。
// 参数、顺序和边界条件都与 mac 相同，测试里的期望值由 mac 原实现算出（RecordingAutoZoomTests）。

/// <summary>最多推近到多少倍（mac ScreenRecordAutoZoomIntensity）：远 1.5、标准 1.8、近 2.2。</summary>
public enum RecordingZoomIntensity { Light, Standard, Strong }

/// <summary>停止操作后多快拉远（mac ScreenRecordAutoZoomSensitivity）。</summary>
public enum RecordingZoomSensitivity { Low, Standard, High }

public enum RecordingInputKind { MouseDown, MouseUp, Scroll, KeyDown }

public enum RecordingMouseButton { Left, Right }

/// <summary>指针位置，按录制区域归一化（0…1，左上为原点）；超出 0…1 表示在区域外。</summary>
public readonly record struct RecordingCursorSample(double Time, double X, double Y)
{
    public bool IsInsideSelection => X is >= 0 and <= 1 && Y is >= 0 and <= 1;
}

/// <summary>一次输入。键盘只记时间，不记按了什么。</summary>
public readonly record struct RecordingInputEvent(double Time, RecordingInputKind Kind, double X, double Y, RecordingMouseButton? Button = null)
{
    public bool IsInsideSelection => X is >= 0 and <= 1 && Y is >= 0 and <= 1;
}

/// <summary>录制期间的指针与输入记录。时间从第一帧视频算起（与编码器同一时钟），选区尺寸以逻辑像素计。</summary>
public sealed record RecordingTelemetry(
    IReadOnlyList<RecordingCursorSample> Cursor,
    IReadOnlyList<RecordingInputEvent> Events,
    double Duration,
    double SelectionWidth,
    double SelectionHeight)
{
    /// <summary>把 <paramref name="offset"/> 当作新的零点（例如第一帧编码的时刻），丢掉之前的记录。</summary>
    public RecordingTelemetry Retimed(double offset, double duration) => new(
        [.. Cursor.Select(sample => sample with { Time = sample.Time - offset }).Where(sample => sample.Time >= 0 && sample.Time <= duration)],
        [.. Events.Select(item => item with { Time = item.Time - offset }).Where(item => item.Time >= 0 && item.Time <= duration)],
        duration, SelectionWidth, SelectionHeight);
}

/// <summary>一个推近的镜头。相邻镜头首尾相接（end == 下一个 start）时直接平移，不先拉远再推近。</summary>
public readonly record struct RecordingZoomShot(double Start, double End, double AnchorTime, double CenterX, double CenterY, double Scale);

/// <summary>一帧的相机：scale == 1 表示看到整个选区；中心按选区归一化，左上为原点。</summary>
public readonly record struct RecordingCameraKeyframe(double Time, double Scale, double CenterX, double CenterY)
{
    public static RecordingCameraKeyframe Identity(double time) => new(time, 1, 0.5, 0.5);

    /// <summary>可见的那一块画面（归一化，左上为原点）。</summary>
    public (double X, double Y, double Width, double Height) VisibleRect
    {
        get
        {
            var span = 1 / Math.Max(Scale, 1);
            return (CenterX - span / 2, CenterY - span / 2, span, span);
        }
    }
}

/// <summary>按固定帧率采样的相机轨迹。</summary>
public sealed class RecordingCameraTrack
{
    public RecordingCameraTrack(int framesPerSecond, IReadOnlyList<RecordingCameraKeyframe> keyframes)
    {
        FramesPerSecond = Math.Max(framesPerSecond, 1);
        Keyframes = keyframes;
    }

    public int FramesPerSecond { get; }

    public IReadOnlyList<RecordingCameraKeyframe> Keyframes { get; }

    /// <summary>任意时刻的相机（相邻关键帧线性插值）；轨迹为空时是整画面。</summary>
    public RecordingCameraKeyframe Sample(double time)
    {
        if (!double.IsFinite(time))
        {
            if (Keyframes.Count == 0) return RecordingCameraKeyframe.Identity(0);
            if (double.IsPositiveInfinity(time)) return Keyframes[^1];
            if (double.IsNegativeInfinity(time)) return Keyframes[0];
            return RecordingCameraKeyframe.Identity(0);
        }
        if (Keyframes.Count == 0) return RecordingCameraKeyframe.Identity(time);
        var first = Keyframes[0];
        var last = Keyframes[^1];
        if (time <= first.Time) return first;
        if (time >= last.Time) return last;
        var position = time * FramesPerSecond;
        var lower = Math.Clamp((int)Math.Floor(position), 0, Keyframes.Count - 1);
        var upper = Math.Min(lower + 1, Keyframes.Count - 1);
        var a = Keyframes[lower];
        var b = Keyframes[upper];
        var span = b.Time - a.Time;
        var t = span > 0 ? Math.Clamp((time - a.Time) / span, 0, 1) : 0;
        return new(time, a.Scale + (b.Scale - a.Scale) * t, a.CenterX + (b.CenterX - a.CenterX) * t, a.CenterY + (b.CenterY - a.CenterY) * t);
    }
}

public sealed record RecordingZoomPlan(IReadOnlyList<RecordingZoomShot> Shots, RecordingCameraTrack Track)
{
    /// <summary>没有任何镜头：原样导出，不必重新编码。</summary>
    public bool IsIdentity => Shots.Count == 0;

    /// <summary>写进诊断日志的一行摘要（与 mac 的格式相同，方便两端对照调参）。</summary>
    public string Summary => Shots.Count == 0
        ? "shots=0"
        : $"shots={Shots.Count} frames={Track.Keyframes.Count} [{string.Join("; ", Shots.Select(shot => string.Create(System.Globalization.CultureInfo.InvariantCulture, $"{shot.Start:0.00}-{shot.End:0.00} x{shot.Scale:0.00} @({shot.CenterX:0.00},{shot.CenterY:0.00})")))}]";
}

public static class RecordingAutoZoom
{
    /// <summary>调参项，与 mac Tuning 同名同值；<see cref="RecordingZoomSensitivity.Standard"/> 就是默认值。</summary>
    public sealed record Tuning
    {
        /// <summary>短边小于这个值（逻辑像素）的选区不运镜。</summary>
        public double MinSelectionEdge { get; init; } = 360;
        /// <summary>推近后短边至少还能看到这么多逻辑像素。</summary>
        public double MinVisiblePoints { get; init; } = 240;
        public double MinScale { get; init; } = 1.4;
        /// <summary>间隔不超过这个时间（秒）的操作可以合进同一个镜头。</summary>
        public double ClusterGap { get; init; } = 2.0;
        /// <summary>操作范围外留的边（归一化）。</summary>
        public double FocusMargin { get; init; } = 0.08;
        /// <summary>在第一次操作前这么久开始推近，操作时镜头已经到位。</summary>
        public double LeadIn { get; init; } = 0.7;
        /// <summary>最后一次操作后镜头保持的时间。</summary>
        public double Hold { get; init; } = 1.2;
        public double MinShotDuration { get; init; } = 1.5;
        /// <summary>间隔小于这个值的镜头连成一次平移。</summary>
        public double ConnectGap { get; init; } = 1.2;
        /// <summary>按下到松开移动超过这个距离（归一化）算拖动。</summary>
        public double DragDistance { get; init; } = 0.03;
        /// <summary>持续至少这么久的滚动会结束当前镜头。</summary>
        public double ScrollBurstDuration { get; init; } = 1.0;
        /// <summary>相隔超过这个时间的滚动属于不同的一段。</summary>
        public double ScrollBurstGap { get; init; } = 0.3;
        /// <summary>跟随指针时，指针保持在画面内缩这么多的安全区里。</summary>
        public double SafeZoneInset { get; init; } = 0.25;
        public double ZoomInDuration { get; init; } = 0.7;
        public double ZoomOutDuration { get; init; } = 0.8;
        /// <summary>平移时长随距离增加（以可见宽度为单位）。</summary>
        public double PanBaseDuration { get; init; } = 0.45;
        public double PanDurationPerView { get; init; } = 0.25;
        public double MaxPanDuration { get; init; } = 1.0;
        /// <summary>为了准时到位可以压缩移动时间，但不短于这个值。</summary>
        public double MinMoveDuration { get; init; } = 0.35;
        /// <summary>平移超过这么多个可见宽度时，中途稍微拉远，让观众看清镜头往哪走。</summary>
        public double PanHopThreshold { get; init; } = 1.0;
        /// <summary>镜头内跟随指针的临界阻尼弹簧（约 4.7/ω 秒稳定）。</summary>
        public double FollowStiffness { get; init; } = 4.0;

        public static Tuning Default { get; } = new();
    }

    public static double MaxScale(this RecordingZoomIntensity intensity) => intensity switch
    {
        RecordingZoomIntensity.Light => 1.5,
        RecordingZoomIntensity.Strong => 2.2,
        _ => 1.8,
    };

    public static Tuning TuningFor(this RecordingZoomSensitivity sensitivity) => sensitivity switch
    {
        RecordingZoomSensitivity.Low => Tuning.Default with { Hold = 2.0, ClusterGap = 3.0, ConnectGap = 1.8, MinShotDuration = 2.0 },
        RecordingZoomSensitivity.High => Tuning.Default with { Hold = 0.6, ClusterGap = 1.2, ConnectGap = 0.8, MinShotDuration = 1.2 },
        _ => Tuning.Default,
    };

    public static RecordingZoomPlan Plan(RecordingTelemetry telemetry, RecordingZoomIntensity intensity, int framesPerSecond, Tuning? tuning = null)
    {
        tuning ??= Tuning.Default;
        var shots = Shots(telemetry, intensity, tuning);
        return new(shots, CameraTrack(telemetry, shots, framesPerSecond, tuning));
    }

    /// <summary>这个选区和强度下允许的最大倍数；选区太小或无效时返回 null（不运镜）。</summary>
    public static double? EffectiveMaxScale(double selectionWidth, double selectionHeight, RecordingZoomIntensity intensity, Tuning? tuning = null)
    {
        tuning ??= Tuning.Default;
        var shortEdge = Math.Min(selectionWidth, selectionHeight);
        if (!double.IsFinite(shortEdge) || shortEdge < tuning.MinSelectionEdge) return null;
        var limit = Math.Min(intensity.MaxScale(), shortEdge / tuning.MinVisiblePoints);
        return limit >= tuning.MinScale ? limit : null;
    }

    // ───────────── 镜头 ─────────────

    private record struct Attention(double Start, double End, double MinX, double MinY, double MaxX, double MaxY);

    private record struct Cluster(double First, double Last, double MinX, double MinY, double MaxX, double MaxY);

    public static List<RecordingZoomShot> Shots(RecordingTelemetry telemetry, RecordingZoomIntensity intensity, Tuning? tuning = null)
    {
        tuning ??= Tuning.Default;
        var duration = telemetry.Duration;
        if (!double.IsFinite(duration) || duration <= 0) return [];
        if (EffectiveMaxScale(telemetry.SelectionWidth, telemetry.SelectionHeight, intensity, tuning) is not { } maxScale) return [];

        // Swift 的 sorted 是稳定排序，这里用 OrderBy（同样稳定）。
        var events = telemetry.Events
            .Where(item => double.IsFinite(item.Time) && double.IsFinite(item.X) && double.IsFinite(item.Y))
            .OrderBy(item => item.Time)
            .ToList();
        var attentions = AttentionPoints(events, duration, tuning);
        if (attentions.Count == 0) return [];
        var scrollBursts = ScrollBurstStarts(events, tuning);
        var keyTimes = events.Where(item => item.Kind == RecordingInputKind.KeyDown).Select(item => item.Time).ToList();

        // 一个镜头在最小倍数下能容纳的最大操作范围。
        var maxSpan = 1 / tuning.MinScale - tuning.FocusMargin * 2;

        var clusters = new List<Cluster>();
        Cluster? current = null;
        var keyIndex = 0;

        void ExtendWithTyping(ref Cluster cluster, double limit)
        {
            while (keyIndex < keyTimes.Count && keyTimes[keyIndex] < limit)
            {
                var time = keyTimes[keyIndex];
                var last = cluster.Last;
                if (time >= last && time - last <= tuning.ClusterGap && !scrollBursts.Any(start => start > last && start <= time))
                {
                    cluster.Last = time;
                }
                keyIndex++;
            }
        }

        foreach (var attention in attentions)
        {
            if (current is { } open)
            {
                ExtendWithTyping(ref open, attention.Start);
                var minX = Math.Min(open.MinX, attention.MinX);
                var minY = Math.Min(open.MinY, attention.MinY);
                var maxX = Math.Max(open.MaxX, attention.MaxX);
                var maxY = Math.Max(open.MaxY, attention.MaxY);
                var closeInTime = attention.Start - open.Last <= tuning.ClusterGap;
                var fitsInView = maxX - minX <= maxSpan && maxY - minY <= maxSpan;
                var openLast = open.Last;
                var interruptedByScroll = scrollBursts.Any(start => start > openLast && start <= attention.Start);
                if (closeInTime && fitsInView && !interruptedByScroll)
                {
                    open.Last = Math.Max(open.Last, attention.End);
                    open.MinX = minX;
                    open.MinY = minY;
                    open.MaxX = maxX;
                    open.MaxY = maxY;
                    current = open;
                    continue;
                }
                clusters.Add(open);
            }
            current = new Cluster(attention.Start, attention.End, attention.MinX, attention.MinY, attention.MaxX, attention.MaxY);
        }
        if (current is { } remaining)
        {
            ExtendWithTyping(ref remaining, double.PositiveInfinity);
            clusters.Add(remaining);
        }

        var shots = clusters.Select(cluster =>
        {
            var width = cluster.MaxX - cluster.MinX + tuning.FocusMargin * 2;
            var height = cluster.MaxY - cluster.MinY + tuning.FocusMargin * 2;
            var fitScale = 1 / Math.Max(width, height);
            var scale = Math.Min(Math.Max(fitScale, tuning.MinScale), maxScale);
            var (centerX, centerY) = ClampCenter((cluster.MinX + cluster.MaxX) / 2, (cluster.MinY + cluster.MaxY) / 2, scale);
            var start = Math.Max(0, cluster.First - tuning.LeadIn);
            var end = Math.Min(duration, Math.Max(cluster.Last + tuning.Hold, start + tuning.MinShotDuration));
            // 长时间滚动会让内容在镜头下移动：滚动一开始就拉远。
            foreach (var scroll in scrollBursts)
            {
                if (scroll > cluster.Last && scroll < end) { end = scroll; break; }
            }
            return new RecordingZoomShot(start, end, cluster.First, centerX, centerY, scale);
        }).ToList();

        // 处理重叠，并把相近的镜头连成平移，避免镜头一推一拉。
        for (var index = 1; index < shots.Count; index++)
        {
            var previous = shots[index - 1];
            var next = shots[index];
            if (next.Start < previous.End)
            {
                // 下一个镜头想多早切就多早切（它的提前量），但不早于上一个镜头的最后一次操作。
                var boundary = Math.Min(Math.Max(next.Start, clusters[index - 1].Last), next.AnchorTime);
                shots[index - 1] = previous with { End = boundary };
                next = next with { Start = boundary };
            }
            else if (next.Start - previous.End < tuning.ConnectGap)
            {
                shots[index - 1] = previous with { End = next.Start };
            }
            shots[index] = next;
        }
        return shots.Where(shot => shot.End > shot.Start).ToList();
    }

    private static List<Attention> AttentionPoints(List<RecordingInputEvent> events, double duration, Tuning tuning)
    {
        var result = new List<Attention>();
        for (var index = 0; index < events.Count; index++)
        {
            var item = events[index];
            if (item.Kind != RecordingInputKind.MouseDown || !item.IsInsideSelection || item.Time < 0 || item.Time > duration) continue;
            RecordingInputEvent? release = null;
            for (var next = index + 1; next < events.Count; next++)
            {
                var candidate = events[next];
                if (candidate.Time - item.Time > 3) break;
                if (candidate.Kind == RecordingInputKind.MouseUp && candidate.Button == item.Button)
                {
                    release = candidate;
                    break;
                }
            }
            if (release is { } up && Hypot(up.X - item.X, up.Y - item.Y) >= tuning.DragDistance)
            {
                var endX = Math.Clamp(up.X, 0, 1);
                var endY = Math.Clamp(up.Y, 0, 1);
                result.Add(new(item.Time, Math.Min(up.Time, duration), Math.Min(item.X, endX), Math.Min(item.Y, endY), Math.Max(item.X, endX), Math.Max(item.Y, endY)));
            }
            else
            {
                result.Add(new(item.Time, item.Time, item.X, item.Y, item.X, item.Y));
            }
        }
        return result;
    }

    /// <summary>足够长、会结束镜头的那些滚动段的开始时间。</summary>
    private static List<double> ScrollBurstStarts(List<RecordingInputEvent> events, Tuning tuning)
    {
        var starts = new List<double>();
        double? burstStart = null;
        var lastScroll = double.NegativeInfinity;
        void Flush()
        {
            if (burstStart is { } start && lastScroll - start >= tuning.ScrollBurstDuration) starts.Add(start);
        }
        foreach (var item in events)
        {
            if (item.Kind != RecordingInputKind.Scroll) continue;
            if (burstStart is null || item.Time - lastScroll > tuning.ScrollBurstGap)
            {
                Flush();
                burstStart = item.Time;
            }
            lastScroll = item.Time;
        }
        Flush();
        return starts;
    }

    // ───────────── 相机 ─────────────

    /// <summary>让这个倍数的画面不超出选区。</summary>
    public static (double X, double Y) ClampCenter(double x, double y, double scale)
    {
        var half = 1 / (2 * Math.Max(scale, 1));
        return (Math.Min(Math.Max(x, half), 1 - half), Math.Min(Math.Max(y, half), 1 - half));
    }

    private readonly record struct CameraState(double Scale, double X, double Y);

    /// <summary>两种相机状态之间的移动：位置和对数倍数按曲线插值；长距离平移中途稍微拉远（hop）。</summary>
    private readonly record struct Move(CameraState From, CameraState To, double Start, double Duration, double Hop)
    {
        public CameraState? State(double time)
        {
            var raw = (time - Start) / Math.Max(Duration, 0.001);
            if (raw >= 1) return null;
            var e = CameraEase(Math.Max(raw, 0));
            var logScale = Math.Log(From.Scale) + (Math.Log(To.Scale) - Math.Log(From.Scale)) * e - Hop * Math.Sin(Math.PI * e);
            return new(Math.Exp(logScale), From.X + (To.X - From.X) * e, From.Y + (To.Y - From.Y) * e);
        }
    }

    public static RecordingCameraTrack CameraTrack(RecordingTelemetry telemetry, IReadOnlyList<RecordingZoomShot> shots, int framesPerSecond, Tuning? tuning = null)
    {
        tuning ??= Tuning.Default;
        var fps = Math.Max(framesPerSecond, 1);
        if (shots.Count == 0 || !double.IsFinite(telemetry.Duration) || telemetry.Duration <= 0) return new(fps, []);
        var dt = 1 / (double)fps;
        var frameCount = (int)Math.Ceiling(telemetry.Duration * fps) + 1;
        var cursor = telemetry.Cursor
            .Where(sample => double.IsFinite(sample.Time) && double.IsFinite(sample.X) && double.IsFinite(sample.Y))
            .OrderBy(sample => sample.Time)
            .ToList();

        var camera = new CameraState(1, 0.5, 0.5);
        Move? move = null;
        var followTarget = (X: 0.5, Y: 0.5);
        var followX = new Spring(0.5);
        var followY = new Spring(0.5);
        int? activeShot = null;
        var shotIndex = 0;
        var keyframes = new List<RecordingCameraKeyframe>(frameCount);

        for (var frame = 0; frame < frameCount; frame++)
        {
            var time = Math.Min(frame * dt, telemetry.Duration);
            while (shotIndex < shots.Count && shots[shotIndex].End <= time) shotIndex++;
            int? shot = shotIndex < shots.Count && shots[shotIndex].Start <= time ? shotIndex : null;

            if (shot != activeShot)
            {
                // 新目标：推近、平移到下一个镜头，或者拉远（保持中心，画面变宽时夹紧会把它滑回中间）。
                var target = shot is { } s ? new CameraState(shots[s].Scale, shots[s].CenterX, shots[s].CenterY) : new CameraState(1, camera.X, camera.Y);
                move = MakeMove(camera, target, time, shot is { } landing ? shots[landing].AnchorTime : null, zoomingIn: activeShot is null, tuning);
                followTarget = (target.X, target.Y);
                activeShot = shot;
            }

            if (move?.State(time) is { } state)
            {
                camera = state;
            }
            else
            {
                if (move is { } finished)
                {
                    camera = finished.To;
                    followX.Pin(camera.X);
                    followY.Pin(camera.Y);
                    move = null;
                }
                // 镜头到位后轻轻跟着指针，指针始终在画面里。
                if (shot is { } inShot && time >= shots[inShot].AnchorTime && CursorPosition(cursor, time) is { } position)
                {
                    followTarget = Follow(followTarget, position, camera.Scale, tuning.SafeZoneInset);
                    followX.Step(followTarget.X, tuning.FollowStiffness, dt);
                    followY.Step(followTarget.Y, tuning.FollowStiffness, dt);
                    camera = camera with { X = followX.Value, Y = followY.Value };
                }
            }

            camera = camera with { Scale = Math.Max(1, camera.Scale) };
            var clamped = ClampCenter(camera.X, camera.Y, camera.Scale);
            if (clamped.X != camera.X) followX.Pin(clamped.X);
            if (clamped.Y != camera.Y) followY.Pin(clamped.Y);
            camera = camera with { X = clamped.X, Y = clamped.Y };
            keyframes.Add(new(time, camera.Scale, camera.X, camera.Y));
        }
        return new(fps, keyframes);
    }

    private static Move MakeMove(CameraState from, CameraState to, double time, double? deadline, bool zoomingIn, Tuning tuning)
    {
        double duration;
        var hop = 0.0;
        if (to.Scale <= 1.0001)
        {
            duration = tuning.ZoomOutDuration;
        }
        else if (zoomingIn || from.Scale <= 1.0001)
        {
            duration = tuning.ZoomInDuration;
        }
        else
        {
            var distance = Hypot(to.X - from.X, to.Y - from.Y);
            var tighter = Math.Min(from.Scale, to.Scale);
            var views = distance * tighter;
            duration = Math.Min(tuning.PanBaseDuration + tuning.PanDurationPerView * views, tuning.MaxPanDuration);
            if (views > tuning.PanHopThreshold)
            {
                // 中途拉远到能同时看到两端，最多拉远一半（对数空间），看起来仍是平移。
                var midScale = Math.Max(1, Math.Min(1 / (distance + 1 / Math.Max(from.Scale, to.Scale)), tighter));
                hop = Math.Min(Math.Max(0, Math.Log(tighter) - Math.Log(midScale)), Math.Log(tighter) / 2);
            }
        }
        // 来得及就在镜头第一次操作时到位；再赶也不短于下限。
        if (deadline is { } landBy) duration = Math.Min(duration, Math.Max(landBy - time, tuning.MinMoveDuration));
        return new(from, to, time, duration, hop);
    }

    /// <summary>相机缓动 cubic-bezier(0.35, 0, 0.15, 1)：起步轻、中段快、落点慢。</summary>
    public static double CameraEase(double t) => CubicBezier(0.35, 0, 0.15, 1, t);

    internal static double CubicBezier(double x1, double y1, double x2, double y2, double t)
    {
        var x = Math.Clamp(t, 0, 1);
        static double Sample(double a, double b, double u)
        {
            var v = 1 - u;
            return 3 * a * v * v * u + 3 * b * v * u * u + u * u * u;
        }
        // 0 ≤ x1、x2 ≤ 1 时 x(u) 单调，二分一定收敛。
        var low = 0.0;
        var high = 1.0;
        var u = x;
        for (var iteration = 0; iteration < 40; iteration++)
        {
            var current = Sample(x1, x2, u);
            if (Math.Abs(current - x) < 1e-7) break;
            if (current < x) low = u; else high = u;
            u = (low + high) / 2;
        }
        return Sample(y1, y2, u);
    }

    /// <summary>只移动刚好够的距离，把指针拉回安全区。</summary>
    internal static (double X, double Y) Follow((double X, double Y) center, (double X, double Y) cursor, double scale, double inset)
    {
        var span = 1 / Math.Max(scale, 1);
        var reach = span / 2 - span * Math.Min(Math.Max(inset, 0), 0.49);
        var x = center.X;
        var y = center.Y;
        if (cursor.X < x - reach) x = cursor.X + reach;
        if (cursor.X > x + reach) x = cursor.X - reach;
        if (cursor.Y < y - reach) y = cursor.Y + reach;
        if (cursor.Y > y + reach) y = cursor.Y - reach;
        return ClampCenter(x, y, scale);
    }

    /// <summary>插值得到的选区内指针位置；在选区外或没有记录时为 null。</summary>
    internal static (double X, double Y)? CursorPosition(List<RecordingCursorSample> samples, double time)
    {
        if (samples.Count == 0) return null;
        var low = 0;
        var high = samples.Count;
        while (low < high)
        {
            var mid = (low + high) / 2;
            if (samples[mid].Time < time) low = mid + 1; else high = mid;
        }
        RecordingCursorSample? after = low < samples.Count ? samples[low] : null;
        RecordingCursorSample? before = low > 0 ? samples[low - 1] : null;
        if (before is { } b && after is { } a && a.Time > b.Time)
        {
            if (!b.IsInsideSelection || !a.IsInsideSelection) return null;
            var t = (time - b.Time) / (a.Time - b.Time);
            return (b.X + (a.X - b.X) * t, b.Y + (a.Y - b.Y) * t);
        }
        if (before is { } onlyBefore) return onlyBefore.IsInsideSelection ? (onlyBefore.X, onlyBefore.Y) : null;
        if (after is { } onlyAfter) return onlyAfter.IsInsideSelection ? (onlyAfter.X, onlyAfter.Y) : null;
        return null;
    }

    private static double Hypot(double x, double y) => double.Hypot(x, y);

    /// <summary>临界阻尼弹簧（解析解，任意步长都稳定）。</summary>
    private sealed class Spring(double value)
    {
        public double Value { get; private set; } = value;
        private double _velocity;

        public void Step(double target, double omega, double dt)
        {
            var delta = Value - target;
            var decay = Math.Exp(-omega * dt);
            var temp = (_velocity + omega * delta) * dt;
            Value = target + (delta + temp) * decay;
            _velocity = (_velocity - omega * temp) * decay;
        }

        public void Pin(double newValue)
        {
            Value = newValue;
            _velocity = 0;
        }
    }
}
