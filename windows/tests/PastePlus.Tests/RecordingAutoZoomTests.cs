using PastePlus.Core.Recording;

namespace PastePlus.Tests;

/// <summary>
/// 自动运镜与 mac 对齐：期望值由 mac 原实现（Sources/PastePlusCore/ScreenRecordAutoZoom.swift）
/// 对同样的输入算出，保留 9 位小数。改了 mac 的调参要重新生成这些数。
/// </summary>
public sealed class RecordingAutoZoomTests
{
    private const double Tolerance = 2e-6;

    private static RecordingTelemetry Single()
    {
        var cursor = Enumerable.Range(0, 120).Select(i => { var t = i / 30.0; return new RecordingCursorSample(t, 0.6 + 0.05 * Math.Sin(t), 0.65); }).ToList();
        return new(cursor,
        [
            new(1.5, RecordingInputKind.MouseDown, 0.62, 0.66, RecordingMouseButton.Left),
            new(1.6, RecordingInputKind.MouseUp, 0.62, 0.66, RecordingMouseButton.Left),
        ], 4, 1280, 720);
    }

    private static RecordingTelemetry FarPan()
    {
        var cursor = Enumerable.Range(0, 300).Select(i =>
        {
            var t = i / 30.0;
            return new RecordingCursorSample(t, t < 4 ? 0.2 + t * 0.01 : 0.8 - (t - 4) * 0.02, t < 4 ? 0.25 : 0.7);
        }).ToList();
        return new(cursor,
        [
            new(1.0, RecordingInputKind.MouseDown, 0.2, 0.25, RecordingMouseButton.Left),
            new(1.1, RecordingInputKind.MouseUp, 0.2, 0.25, RecordingMouseButton.Left),
            new(1.5, RecordingInputKind.KeyDown, 0.2, 0.25),
            new(2.2, RecordingInputKind.KeyDown, 0.2, 0.25),
            new(4.2, RecordingInputKind.MouseDown, 0.8, 0.7, RecordingMouseButton.Left),
            new(4.6, RecordingInputKind.MouseUp, 0.86, 0.75, RecordingMouseButton.Left),
            new(6.0, RecordingInputKind.MouseDown, 0.82, 0.72, RecordingMouseButton.Right),
            new(6.1, RecordingInputKind.MouseUp, 0.82, 0.72, RecordingMouseButton.Right),
        ], 10, 1920, 1080);
    }

    private static RecordingTelemetry Scroll()
    {
        var events = new List<RecordingInputEvent>
        {
            new(0.8, RecordingInputKind.MouseDown, 0.4, 0.4, RecordingMouseButton.Left),
            new(0.9, RecordingInputKind.MouseUp, 0.4, 0.4, RecordingMouseButton.Left),
        };
        for (var i = 0; i < 20; i++) events.Add(new(2.0 + i * 0.1, RecordingInputKind.Scroll, 0.4, 0.45));
        events.Add(new(5.0, RecordingInputKind.MouseDown, 0.45, 0.42, RecordingMouseButton.Left));
        events.Add(new(5.05, RecordingInputKind.MouseUp, 0.45, 0.42, RecordingMouseButton.Left));
        return new([], events, 8, 1000, 800);
    }

    [Fact]
    public void SingleClickMatchesMac() => AssertPlan(
        RecordingAutoZoom.Plan(Single(), RecordingZoomIntensity.Standard, 30, RecordingZoomSensitivity.Standard.TuningFor()),
        SingleShots, SingleKeys, SingleFrames, SingleSample);

    [Fact]
    public void FarPanWithTypingAndDragMatchesMac() => AssertPlan(
        RecordingAutoZoom.Plan(FarPan(), RecordingZoomIntensity.Strong, 24, RecordingZoomSensitivity.High.TuningFor()),
        FarPanShots, FarPanKeys, FarPanFrames, FarPanSample);

    [Fact]
    public void LongScrollEndsShotLikeMac() => AssertPlan(
        RecordingAutoZoom.Plan(Scroll(), RecordingZoomIntensity.Light, 15, RecordingZoomSensitivity.Low.TuningFor()),
        ScrollShots, ScrollKeys, ScrollFrames, ScrollSample);

    [Fact]
    public void SmallSelectionNeverZooms()
    {
        var plan = RecordingAutoZoom.Plan(new([], [new(0.5, RecordingInputKind.MouseDown, 0.5, 0.5, RecordingMouseButton.Left)], 3, 300, 300),
            RecordingZoomIntensity.Standard, 30);
        Assert.True(plan.IsIdentity);
        Assert.Empty(plan.Track.Keyframes);
        Assert.Equal(new RecordingCameraKeyframe(1, 1, 0.5, 0.5), plan.Track.Sample(1));
    }

    [Fact]
    public void CameraEaseMatchesMac()
    {
        foreach (var row in Ease) Assert.Equal(row[1], RecordingAutoZoom.CameraEase(row[0]), Tolerance);
    }

    [Fact]
    public void RetimedDropsSamplesBeforeFirstFrame()
    {
        var retimed = new RecordingTelemetry([new(0.2, 0.5, 0.5), new(1.0, 0.6, 0.6)], [new(0.1, RecordingInputKind.KeyDown, 0, 0), new(0.9, RecordingInputKind.MouseDown, 0.5, 0.5, RecordingMouseButton.Left)], 5, 800, 600)
            .Retimed(0.5, 2);
        Assert.Equal([new RecordingCursorSample(0.5, 0.6, 0.6)], retimed.Cursor);
        Assert.Single(retimed.Events);
        Assert.Equal(0.4, retimed.Events[0].Time, 9);
        Assert.Equal(2, retimed.Duration);
    }

    private static void AssertPlan(RecordingZoomPlan plan, double[][] shots, double[][] keys, int frames, double[] sample)
    {
        Assert.Equal(shots.Length, plan.Shots.Count);
        for (var index = 0; index < shots.Length; index++)
        {
            var shot = plan.Shots[index];
            double[] actual = [shot.Start, shot.End, shot.AnchorTime, shot.CenterX, shot.CenterY, shot.Scale];
            for (var field = 0; field < actual.Length; field++) Assert.Equal(shots[index][field], actual[field], Tolerance);
        }
        Assert.Equal(frames, plan.Track.Keyframes.Count);
        foreach (var row in keys)
        {
            var keyframe = plan.Track.Keyframes[(int)row[0]];
            Assert.Equal(row[1], keyframe.Time, Tolerance);
            Assert.Equal(row[2], keyframe.Scale, Tolerance);
            Assert.Equal(row[3], keyframe.CenterX, Tolerance);
            Assert.Equal(row[4], keyframe.CenterY, Tolerance);
        }
        var sampled = plan.Track.Sample(1.234);
        Assert.Equal(sample[0], sampled.Scale, Tolerance);
        Assert.Equal(sample[1], sampled.CenterX, Tolerance);
        Assert.Equal(sample[2], sampled.CenterY, Tolerance);
    }

    private static readonly double[][] SingleShots =
    [
        [0.8, 2.7, 1.5, 0.62, 0.66, 1.8],
    ];

    private static readonly double[][] SingleKeys =
    [
        [0.0, 0.0, 1.0, 0.5, 0.5],
        [10.0, 0.333333333, 1.0, 0.5, 0.5],
        [20.0, 0.666666667, 1.0, 0.5, 0.5],
        [30.0, 1.0, 1.287178875, 0.5515397, 0.568719601],
        [40.0, 1.333333333, 1.766767146, 0.616195506, 0.654927341],
        [50.0, 1.666666667, 1.8, 0.62, 0.66],
        [60.0, 2.0, 1.8, 0.62, 0.66],
        [70.0, 2.333333333, 1.8, 0.62, 0.66],
        [80.0, 2.666666667, 1.8, 0.62, 0.66],
        [90.0, 3.0, 1.238642368, 0.596332232, 0.596332232],
        [100.0, 3.333333333, 1.013982183, 0.506894689, 0.506894689],
        [110.0, 3.666666667, 1.0, 0.5, 0.5],
        [120.0, 4.0, 1.0, 0.5, 0.5],
    ];

    private static readonly double[] SingleSample = [1.70366917, 0.608770484, 0.645027312];

    private const int SingleFrames = 121;

    private static readonly double[][] FarPanShots =
    [
        [0.3, 3.5, 1.0, 0.227272727, 0.25, 2.2],
        [3.5, 5.3, 4.2, 0.772727273, 0.725, 2.2],
        [5.3, 6.6, 6.0, 0.772727273, 0.72, 2.2],
    ];

    private static readonly double[][] FarPanKeys =
    [
        [0.0, 0.0, 1.0, 0.5, 0.5],
        [20.0, 0.833333333, 2.139534361, 0.236912659, 0.258836604],
        [40.0, 1.666666667, 2.2, 0.227272727, 0.25],
        [60.0, 2.5, 2.2, 0.227272727, 0.25],
        [80.0, 3.333333333, 2.2, 0.227272727, 0.25],
        [100.0, 4.166666667, 2.197051375, 0.772136597, 0.72448562],
        [120.0, 5.0, 2.2, 0.772727273, 0.725],
        [140.0, 5.833333333, 2.2, 0.772727273, 0.72],
        [160.0, 6.666666667, 2.185454558, 0.771214644, 0.72],
        [180.0, 7.5, 1.0, 0.5, 0.5],
        [200.0, 8.333333333, 1.0, 0.5, 0.5],
        [220.0, 9.166666667, 1.0, 0.5, 0.5],
        [240.0, 10.0, 1.0, 0.5, 0.5],
    ];

    private static readonly double[] FarPanSample = [2.2, 0.227272727, 0.25];

    private const int FarPanFrames = 241;

    private static readonly double[][] ScrollShots =
    [
        [0.1, 2.0, 0.8, 0.4, 0.4, 1.5],
        [4.3, 7.0, 5.0, 0.45, 0.42, 1.5],
    ];

    private static readonly double[][] ScrollKeys =
    [
        [0.0, 0.0, 1.0, 0.5, 0.5],
        [10.0, 0.666666667, 1.486914154, 0.402161018, 0.402161018],
        [20.0, 1.333333333, 1.5, 0.4, 0.4],
        [30.0, 2.0, 1.5, 0.4, 0.4],
        [40.0, 2.666666667, 1.005928995, 0.497052975, 0.497052975],
        [50.0, 3.333333333, 1.0, 0.5, 0.5],
        [60.0, 4.0, 1.0, 0.5, 0.5],
        [70.0, 4.666666667, 1.389313256, 0.459452792, 0.435124467],
        [80.0, 5.333333333, 1.5, 0.45, 0.42],
        [90.0, 6.0, 1.5, 0.45, 0.42],
        [100.0, 6.666666667, 1.5, 0.45, 0.42],
        [110.0, 7.333333333, 1.126532722, 0.45, 0.443839749],
        [120.0, 8.0, 1.0, 0.5, 0.5],
    ];

    private static readonly double[] ScrollSample = [1.5, 0.4, 0.4];

    private const int ScrollFrames = 121;

    private static readonly double[][] SmallShots =
    [
    ];

    private static readonly double[][] SmallKeys =
    [
    ];

    private const int SmallFrames = 0;

    private static readonly double[][] Ease =
    [
        [0.0, 0.0],
        [0.1, 0.035511021],
        [0.25, 0.327691079],
        [0.5, 0.810944168],
        [0.75, 0.964653582],
        [0.9, 0.99502948],
        [1.0, 1.0],
    ];
}
