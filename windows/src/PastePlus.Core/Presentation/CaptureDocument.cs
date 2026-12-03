namespace PastePlus.Core.Presentation;

public enum CaptureTool { Select, Line, Rectangle, Arrow, Text, Pen, Mosaic }

/// <summary>标注坐标相对选区归一化，缩放预览与原始像素导出共用同一份数据。</summary>
public readonly record struct CapturePoint(double X, double Y)
{
    public static CapturePoint Inside(double x, double y, double width, double height) =>
        new(Math.Clamp(x / width, 0, 1), Math.Clamp(y / height, 0, 1));
}

public sealed record CaptureAnnotation(CaptureTool Tool, CapturePoint Start, CapturePoint End, uint Color, double Size, string Text = "", int? SequenceNumber = null, double CornerRadius = 0)
{
    public CapturePoint[] Points { get; init; } = [];
    public string LineStyle { get; init; } = "solid";
    public double Curvature { get; init; }

    public CapturePoint[] CurvePoints(int count = 48) => Enumerable.Range(0, count + 1).Select(index =>
    {
        var position = index / (double)count; var bend = 2 * position * (1 - position) * Curvature;
        return new CapturePoint(Start.X + (End.X - Start.X) * position - (End.Y - Start.Y) * bend, Start.Y + (End.Y - Start.Y) * position + (End.X - Start.X) * bend);
    }).ToArray();
    public Guid Id { get; init; } = Guid.NewGuid();
    public string DisplayText => Tool == CaptureTool.Text && SequenceNumber is { } number ? $"{SequenceLabel(number)} {Text}" : Text;

    public static string SequenceLabel(int number) => number is >= 1 and <= 20 ? char.ConvertFromUtf32(0x245F + number) : $"({number})";

    public double RectangleRadius(double width, double height) => Tool == CaptureTool.Rectangle
        ? Math.Clamp(CornerRadius, 0, Math.Min(Math.Abs(End.X - Start.X) * width, Math.Abs(End.Y - Start.Y) * height) / 2) : 0;

    public bool IsValid => Tool switch
    {
        CaptureTool.Text => !string.IsNullOrWhiteSpace(Text),
        CaptureTool.Select => false,
        CaptureTool.Rectangle => Math.Abs(End.X - Start.X) > 0.002 && Math.Abs(End.Y - Start.Y) > 0.002,
        CaptureTool.Pen => Points.Length > 1,
        CaptureTool.Mosaic => Math.Abs(End.X - Start.X) > 0.002 && Math.Abs(End.Y - Start.Y) > 0.002,
        _ => Math.Abs(End.X - Start.X) > 0.002 || Math.Abs(End.Y - Start.Y) > 0.002,
    };

    /// <summary>箭头头部沿用 mac 的长度规则，短箭头不越过起点。</summary>
    public (CapturePoint Left, CapturePoint Right, CapturePoint Shaft)? ArrowHead(double width, double height)
    {
        var deltaX = (End.X - Start.X) * width;
        var deltaY = (End.Y - Start.Y) * height;
        var length = Math.Sqrt(deltaX * deltaX + deltaY * deltaY);
        if (length < 1) return null;
        var head = Math.Min(length, Math.Max(Size * 3.5, Math.Min(width, height) * 0.03));
        var shaftX = End.X * width - deltaX / length * head;
        var shaftY = End.Y * height - deltaY / length * head;
        return (new(shaftX - deltaY / length * head * 0.45, shaftY + deltaX / length * head * 0.45),
            new(shaftX + deltaY / length * head * 0.45, shaftY - deltaX / length * head * 0.45), new(shaftX, shaftY));
    }

    /// <summary>命中使用像素空间，宽选区不会把斜线的可点击范围拉伸。</summary>
    public bool Hits(CapturePoint point, double width, double height, double tolerance)
    {
        var pointX = point.X * width;
        var pointY = point.Y * height;
        var left = Math.Min(Start.X, End.X) * width;
        var top = Math.Min(Start.Y, End.Y) * height;
        var right = Math.Max(Start.X, End.X) * width;
        var bottom = Math.Max(Start.Y, End.Y) * height;
        if (Tool == CaptureTool.Text) return pointX >= left - tolerance && pointX <= right + tolerance && pointY >= top - tolerance && pointY <= bottom + tolerance;
        if (SequenceNumber is not null)
        {
            var badge = CaptureSequenceBadge.For(this, width, height);
            if (Math.Pow(pointX - badge.CenterX, 2) + Math.Pow(pointY - badge.CenterY, 2) <= Math.Pow(badge.Radius + tolerance, 2)) return true;
        }
        var padding = Math.Max(tolerance, Size * 1.5);
        if (Tool == CaptureTool.Mosaic) return pointX >= left && pointX <= right && pointY >= top && pointY <= bottom;
        if (Tool == CaptureTool.Arrow && Curvature != 0) return CurvePoints().Zip(CurvePoints().Skip(1)).Any(pair => Distance(pair.First.X * width, pair.First.Y * height, pair.Second.X * width, pair.Second.Y * height) <= padding);
        if (Tool == CaptureTool.Pen) return Points.Zip(Points.Skip(1)).Any(pair => Distance(pair.First.X * width, pair.First.Y * height, pair.Second.X * width, pair.Second.Y * height) <= padding);
        if (Tool == CaptureTool.Rectangle)
        {
            var radius = RectangleRadius(width, height);
            var distanceX = Math.Abs(pointX - (left + right) / 2) - (right - left) / 2 + radius;
            var distanceY = Math.Abs(pointY - (top + bottom) / 2) - (bottom - top) / 2 + radius;
            var distance = Math.Sqrt(Math.Pow(Math.Max(distanceX, 0), 2) + Math.Pow(Math.Max(distanceY, 0), 2)) + Math.Min(Math.Max(distanceX, distanceY), 0) - radius;
            return Math.Abs(distance) <= padding;
        }
        if (Distance(Start.X * width, Start.Y * height, End.X * width, End.Y * height) <= padding) return true;
        return Tool == CaptureTool.Arrow && ArrowHead(width, height) is { } head &&
            (Distance(head.Left.X, head.Left.Y, End.X * width, End.Y * height) <= padding || Distance(head.Right.X, head.Right.Y, End.X * width, End.Y * height) <= padding);

        double Distance(double startX, double startY, double endX, double endY)
        {
            var deltaX = endX - startX;
            var deltaY = endY - startY;
            var lengthSquared = deltaX * deltaX + deltaY * deltaY;
            var position = lengthSquared == 0 ? 0 : Math.Clamp(((pointX - startX) * deltaX + (pointY - startY) * deltaY) / lengthSquared, 0, 1);
            return Math.Sqrt(Math.Pow(pointX - startX - position * deltaX, 2) + Math.Pow(pointY - startY - position * deltaY, 2));
        }
    }

    /// <summary>拖动整体夹在选区内，保留反向绘制的起点与序号位置。</summary>
    public CaptureAnnotation Moved(double deltaX, double deltaY)
    {
        var minimumX = -Math.Min(Start.X, End.X); var maximumX = 1 - Math.Max(Start.X, End.X);
        var minimumY = -Math.Min(Start.Y, End.Y); var maximumY = 1 - Math.Max(Start.Y, End.Y);
        if (minimumX <= maximumX) deltaX = Math.Clamp(deltaX, minimumX, maximumX);
        if (minimumY <= maximumY) deltaY = Math.Clamp(deltaY, minimumY, maximumY);
        return this with { Start = new(Start.X + deltaX, Start.Y + deltaY), End = new(End.X + deltaX, End.Y + deltaY), Points = Points.Select(point => new CapturePoint(point.X + deltaX, point.Y + deltaY)).ToArray() };
    }
}

/// <summary>编号徽标与 mac 共用起点上方、贴近顶部时改放下方的规则。</summary>
public readonly record struct CaptureSequenceBadge(double CenterX, double CenterY, double Radius, double FontSize)
{
    public static CaptureSequenceBadge For(CaptureAnnotation annotation, double width, double height)
    {
        var font = Math.Max(10, 0.032 * Math.Min(width, height));
        var radius = font * 0.78;
        var offset = annotation.Size / 2 + font * 0.3 + radius;
        var centerY = annotation.Start.Y * height - offset;
        if (centerY - radius < 0) centerY = annotation.Start.Y * height + offset;
        return new(annotation.Start.X * width, centerY, radius, font);
    }
}

/// <summary>落笔、编辑、移动与删除各占一个撤销节点，最多保留最近 50 步。</summary>
public sealed class CaptureDocument
{
    private readonly List<CaptureAnnotation> _annotations = [];
    private readonly List<CaptureAnnotation[]> _undo = [];
    private readonly Stack<CaptureAnnotation[]> _redo = [];
    public IReadOnlyList<CaptureAnnotation> Annotations => _annotations;
    public bool CanUndo => _undo.Count > 0;
    public bool CanRedo => _redo.Count > 0;
    public int NextNumber => _annotations.Max(annotation => annotation.SequenceNumber) is { } number ? number + 1 : 1;

    public void Add(CaptureAnnotation annotation)
    {
        if (!annotation.IsValid) return;
        Checkpoint();
        _annotations.Add(annotation);
    }

    public void Replace(CaptureAnnotation annotation)
    {
        var index = _annotations.FindIndex(existing => existing.Id == annotation.Id);
        if (index < 0 || !annotation.IsValid || _annotations[index] == annotation) return;
        Checkpoint();
        _annotations[index] = annotation;
    }

    /// <summary>
    /// 改颜色：点选过的标注优先（与删除相同），否则改最新添加的那条；作为一个撤销节点。
    /// 马赛克没有颜色、颜色相同或点选的已不存在时不改，返回 false。与 mac ScreenshotAnnotationRecolor 一致。
    /// </summary>
    public bool Recolor(Guid? selected, uint color)
    {
        var target = selected is { } id ? _annotations.FirstOrDefault(annotation => annotation.Id == id) : _annotations.LastOrDefault();
        if (target is null || target.Tool == CaptureTool.Mosaic || target.Color == color) return false;
        Replace(target with { Color = color });
        return true;
    }

    public void Delete(Guid id, bool renumber = true)
    {
        var index = _annotations.FindIndex(annotation => annotation.Id == id);
        if (index < 0) return;
        Checkpoint();
        var numbered = _annotations[index].SequenceNumber is not null;
        _annotations.RemoveAt(index);
        if (!numbered || !renumber) return;
        var next = 1;
        for (var current = 0; current < _annotations.Count; current++)
            if (_annotations[current].SequenceNumber is not null) _annotations[current] = _annotations[current] with { SequenceNumber = next++ };
    }

    private void Checkpoint()
    {
        _undo.Add(_annotations.ToArray());
        if (_undo.Count > 50) _undo.RemoveAt(0);
        _redo.Clear();
    }

    public void Undo()
    {
        if (!CanUndo) return;
        _redo.Push(_annotations.ToArray());
        _annotations.Clear();
        _annotations.AddRange(_undo[^1]);
        _undo.RemoveAt(_undo.Count - 1);
    }

    public void Redo()
    {
        if (!CanRedo) return;
        _undo.Add(_annotations.ToArray());
        _annotations.Clear();
        _annotations.AddRange(_redo.Pop());
    }

    public void Clear() { _annotations.Clear(); _undo.Clear(); _redo.Clear(); }

    public void Rebase(CaptureRegion oldRegion, CaptureRegion newRegion)
    {
        if (!oldRegion.IsValid || !newRegion.IsValid) throw new ArgumentException("截图选区无效");
        if (oldRegion == newRegion) return;
        CaptureAnnotation Transform(CaptureAnnotation annotation)
        {
            CapturePoint Point(CapturePoint point) => new((oldRegion.X + point.X * oldRegion.Width - newRegion.X) / newRegion.Width, (oldRegion.Y + point.Y * oldRegion.Height - newRegion.Y) / newRegion.Height);
            return annotation with { Start = Point(annotation.Start), End = Point(annotation.End), Points = annotation.Points.Select(Point).ToArray() };
        }
        for (var index = 0; index < _annotations.Count; index++) _annotations[index] = Transform(_annotations[index]);
        for (var index = 0; index < _undo.Count; index++) _undo[index] = _undo[index].Select(Transform).ToArray();
        var redo = _redo.Select(checkpoint => checkpoint.Select(Transform).ToArray()).ToArray();
        _redo.Clear();
        foreach (var checkpoint in redo.Reverse()) _redo.Push(checkpoint);
    }
}
