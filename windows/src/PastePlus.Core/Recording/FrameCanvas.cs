namespace PastePlus.Core.Recording;

/// <summary>
/// 直接在 BGRA 帧（自上而下、每行 <c>stride</c> 字节）上画录屏叠加：抗锯齿圆环 / 圆点（点击波纹）和圆角矩形（按键标签底）。
/// 只画很小的一块区域，逐像素按覆盖率混合，不依赖任何图形库，采集线程上直接用。
/// </summary>
public readonly ref struct FrameCanvas(Span<byte> pixels, int width, int height, int stride)
{
    private readonly Span<byte> _pixels = pixels;

    public int Width { get; } = width;
    public int Height { get; } = height;

    /// <summary>
    /// 圆环描边。<paramref name="dash"/> 给出虚线的实 / 空长度（沿圆周，像素），为 null 时是实线（mac 右键波纹是 4/3 的虚线）。
    /// </summary>
    public void StrokeCircle(double centerX, double centerY, double radius, double lineWidth, byte r, byte g, byte b, double opacity, (double On, double Off)? dash = null)
    {
        if (opacity <= 0 || radius <= 0) return;
        var half = lineWidth / 2;
        var reach = radius + half + 1;
        Bounds(centerX - reach, centerY - reach, centerX + reach, centerY + reach, out var left, out var top, out var right, out var bottom);
        var period = dash is { } pattern ? pattern.On + pattern.Off : 0;
        for (var y = top; y < bottom; y++)
        {
            var dy = y + 0.5 - centerY;
            for (var x = left; x < right; x++)
            {
                var dx = x + 0.5 - centerX;
                var distance = Math.Sqrt(dx * dx + dy * dy);
                var coverage = Math.Clamp(half + 0.5 - Math.Abs(distance - radius), 0, 1);
                if (coverage <= 0) continue;
                if (dash is { } on && period > 0)
                {
                    // 从正上方顺时针量弧长，落在“空”的那段就跳过。
                    var angle = Math.Atan2(dx, -dy);
                    if (angle < 0) angle += 2 * Math.PI;
                    if (angle * radius % period >= on.On) continue;
                }
                Blend(x, y, r, g, b, coverage * opacity);
            }
        }
    }

    public void FillCircle(double centerX, double centerY, double radius, byte r, byte g, byte b, double opacity)
    {
        if (opacity <= 0 || radius <= 0) return;
        var reach = radius + 1;
        Bounds(centerX - reach, centerY - reach, centerX + reach, centerY + reach, out var left, out var top, out var right, out var bottom);
        for (var y = top; y < bottom; y++)
        {
            var dy = y + 0.5 - centerY;
            for (var x = left; x < right; x++)
            {
                var dx = x + 0.5 - centerX;
                var coverage = Math.Clamp(radius + 0.5 - Math.Sqrt(dx * dx + dy * dy), 0, 1);
                if (coverage > 0) Blend(x, y, r, g, b, coverage * opacity);
            }
        }
    }

    /// <summary>圆角矩形填充，可选 1 像素描边（按有符号距离算覆盖率，边缘抗锯齿）。</summary>
    public void FillRoundedRect(double x, double y, double width, double height, double radius, byte r, byte g, byte b, double opacity,
        (byte R, byte G, byte B, double Opacity)? stroke = null)
    {
        if (width <= 0 || height <= 0) return;
        radius = Math.Clamp(radius, 0, Math.Min(width, height) / 2);
        Bounds(x - 1, y - 1, x + width + 1, y + height + 1, out var left, out var top, out var right, out var bottom);
        var centerX = x + width / 2;
        var centerY = y + height / 2;
        var halfWidth = width / 2 - radius;
        var halfHeight = height / 2 - radius;
        for (var row = top; row < bottom; row++)
        {
            var qy = Math.Abs(row + 0.5 - centerY) - halfHeight;
            for (var column = left; column < right; column++)
            {
                var qx = Math.Abs(column + 0.5 - centerX) - halfWidth;
                var outside = Math.Sqrt(Math.Max(qx, 0) * Math.Max(qx, 0) + Math.Max(qy, 0) * Math.Max(qy, 0));
                var distance = outside + Math.Min(Math.Max(qx, qy), 0) - radius; // < 0 在内部
                var coverage = Math.Clamp(0.5 - distance, 0, 1);
                if (coverage <= 0) continue;
                Blend(column, row, r, g, b, coverage * opacity);
                if (stroke is { } line)
                {
                    var edge = Math.Clamp(1 - Math.Abs(distance + 0.5), 0, 1);
                    if (edge > 0) Blend(column, row, line.R, line.G, line.B, edge * line.Opacity);
                }
            }
        }
    }

    private void Bounds(double minX, double minY, double maxX, double maxY, out int left, out int top, out int right, out int bottom)
    {
        left = Math.Clamp((int)Math.Floor(minX), 0, Width);
        top = Math.Clamp((int)Math.Floor(minY), 0, Height);
        right = Math.Clamp((int)Math.Ceiling(maxX), 0, Width);
        bottom = Math.Clamp((int)Math.Ceiling(maxY), 0, Height);
    }

    private void Blend(int x, int y, byte r, byte g, byte b, double alpha)
    {
        var offset = y * stride + x * 4;
        var a = (int)Math.Round(Math.Clamp(alpha, 0, 1) * 256);
        var inverse = 256 - a;
        _pixels[offset] = (byte)((_pixels[offset] * inverse + b * a) >> 8);
        _pixels[offset + 1] = (byte)((_pixels[offset + 1] * inverse + g * a) >> 8);
        _pixels[offset + 2] = (byte)((_pixels[offset + 2] * inverse + r * a) >> 8);
        _pixels[offset + 3] = 255;
    }
}

/// <summary>
/// 帧缩放：可分离的三角（双线性）滤波，缩小时按缩小倍数加宽滤波范围（相当于先低通再采样），
/// 放大时就是普通双线性。用于自动运镜按镜头裁剪放大、GIF 缩到 800 宽。权重预先算好、定点运算。
/// </summary>
public sealed class FrameResampler
{
    private readonly int _targetWidth;
    private readonly int _targetHeight;
    private readonly AxisPlan _colPlan = new();
    private readonly AxisPlan _rowPlan = new();
    private byte[] _horizontal = [];

    public FrameResampler(int targetWidth, int targetHeight)
    {
        if (targetWidth < 1 || targetHeight < 1) throw new ArgumentOutOfRangeException(nameof(targetWidth));
        _targetWidth = targetWidth;
        _targetHeight = targetHeight;
    }

    /// <summary>
    /// 把源帧里 (x, y, width, height) 这块（源像素坐标，可以带小数）缩放到目标尺寸，写入 <paramref name="target"/>（紧凑排列）。
    /// </summary>
    public void Resample(ReadOnlySpan<byte> source, int sourceWidth, int sourceHeight, int sourceStride,
        double x, double y, double width, double height, Span<byte> target)
    {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(sourceWidth);
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(sourceHeight);
        if (!double.IsFinite(x) || !double.IsFinite(y) || !double.IsFinite(width) || !double.IsFinite(height))
            throw new ArgumentOutOfRangeException(nameof(x), "裁剪区域参数必须为有限数值");
        if (target.Length < _targetWidth * _targetHeight * 4) throw new ArgumentException("目标缓冲区太小", nameof(target));
        width = Math.Max(width, 1e-3);
        height = Math.Max(height, 1e-3);
        UpdatePlan(_colPlan, _targetWidth, x, width, sourceWidth);
        UpdatePlan(_rowPlan, _targetHeight, y, height, sourceHeight);

        // 第一遍：只处理目标需要的源行，横向缩放到目标宽度。
        var firstRow = _rowPlan.Min;
        var rowCount = _rowPlan.Max - _rowPlan.Min + 1;
        var needed = rowCount * _targetWidth * 4;
        if (_horizontal.Length < needed) _horizontal = new byte[needed];
        for (var row = 0; row < rowCount; row++)
        {
            var sourceRow = source.Slice((firstRow + row) * sourceStride, sourceWidth * 4);
            var output = _horizontal.AsSpan(row * _targetWidth * 4, _targetWidth * 4);
            for (var column = 0; column < _targetWidth; column++)
            {
                var start = _colPlan.Starts[column];
                var weightOffset = _colPlan.Offsets[column];
                var tapCount = _colPlan.Lengths[column];
                int b = 0, g = 0, r = 0;
                for (var tap = 0; tap < tapCount; tap++)
                {
                    var offset = (start + tap) * 4;
                    var weight = _colPlan.Weights[weightOffset + tap];
                    b += sourceRow[offset] * weight;
                    g += sourceRow[offset + 1] * weight;
                    r += sourceRow[offset + 2] * weight;
                }
                var o = column * 4;
                output[o] = Clamp(b);
                output[o + 1] = Clamp(g);
                output[o + 2] = Clamp(r);
                output[o + 3] = 255;
            }
        }

        // 第二遍：纵向。
        var stride = _targetWidth * 4;
        for (var row = 0; row < _targetHeight; row++)
        {
            var start = _rowPlan.Starts[row];
            var weightOffset = _rowPlan.Offsets[row];
            var tapCount = _rowPlan.Lengths[row];
            var output = target.Slice(row * stride, stride);
            for (var index = 0; index < stride; index += 4)
            {
                int b = 0, g = 0, r = 0;
                for (var tap = 0; tap < tapCount; tap++)
                {
                    var offset = (start - firstRow + tap) * stride + index;
                    var weight = _rowPlan.Weights[weightOffset + tap];
                    b += _horizontal[offset] * weight;
                    g += _horizontal[offset + 1] * weight;
                    r += _horizontal[offset + 2] * weight;
                }
                output[index] = Clamp(b);
                output[index + 1] = Clamp(g);
                output[index + 2] = Clamp(r);
                output[index + 3] = 255;
            }
        }
    }

    private static byte Clamp(int value)
    {
        value = (value + (1 << 13)) >> 14;
        return (byte)(value < 0 ? 0 : value > 255 ? 255 : value);
    }

    private sealed class AxisPlan
    {
        public bool Valid;
        public int Count;
        public double Origin;
        public double Span;
        public int Limit;
        public int Min;
        public int Max;
        public int[] Starts = [];
        public int[] Offsets = [];
        public int[] Lengths = [];
        public int[] Weights = [];
        public double[] Scratch = [];
    }

    /// <summary>每个目标像素对应的源像素范围和定点权重（和为 2^14），参数相同时直接复用上一帧。</summary>
    private static void UpdatePlan(AxisPlan plan, int count, double origin, double span, int limit)
    {
        if (plan.Valid && plan.Count == count && plan.Origin == origin && plan.Span == span && plan.Limit == limit) return;

        if (plan.Starts.Length < count)
        {
            plan.Starts = new int[count];
            plan.Offsets = new int[count];
            plan.Lengths = new int[count];
        }

        var scale = span / count;                  // 每个目标像素覆盖多少个源像素
        var support = Math.Max(1, scale);          // 缩小时加宽滤波
        int min = int.MaxValue, max = int.MinValue;
        var weightPos = 0;

        for (var index = 0; index < count; index++)
        {
            var center = origin + (index + 0.5) * scale - 0.5;
            var first = Math.Clamp((int)Math.Floor(center - support), 0, limit - 1);
            var last = Math.Clamp((int)Math.Ceiling(center + support), 0, limit - 1);
            var tapCount = last - first + 1;
            if (plan.Scratch.Length < tapCount) plan.Scratch = new double[tapCount];

            double total = 0;
            for (var tap = 0; tap < tapCount; tap++)
            {
                var weight = Math.Max(0, 1 - Math.Abs(first + tap - center) / support);
                plan.Scratch[tap] = weight;
                total += weight;
            }

            if (total <= 0)
            {
                // 退化情况（区域落在边缘外）：取最近的像素。
                var nearest = Math.Clamp((int)Math.Round(center), 0, limit - 1);
                if (plan.Weights.Length < weightPos + 1)
                    Array.Resize(ref plan.Weights, Math.Max(weightPos + 1, Math.Max(64, plan.Weights.Length * 2)));
                plan.Starts[index] = nearest;
                plan.Offsets[index] = weightPos;
                plan.Lengths[index] = 1;
                plan.Weights[weightPos++] = 1 << 14;
                min = Math.Min(min, nearest);
                max = Math.Max(max, nearest);
                continue;
            }

            if (plan.Weights.Length < weightPos + tapCount)
                Array.Resize(ref plan.Weights, Math.Max(weightPos + tapCount, Math.Max(64, plan.Weights.Length * 2)));

            var assigned = 0;
            var largest = 0;
            for (var tap = 0; tap < tapCount; tap++)
            {
                var w = (int)Math.Round(plan.Scratch[tap] / total * (1 << 14));
                plan.Weights[weightPos + tap] = w;
                assigned += w;
                if (w > plan.Weights[weightPos + largest]) largest = tap;
            }
            plan.Weights[weightPos + largest] += (1 << 14) - assigned; // 舍入误差补到最大的权重上，保证总和不变（纯色不变色）
            plan.Starts[index] = first;
            plan.Offsets[index] = weightPos;
            plan.Lengths[index] = tapCount;
            weightPos += tapCount;
            min = Math.Min(min, first);
            max = Math.Max(max, last);
        }

        plan.Min = min;
        plan.Max = max;
        plan.Count = count;
        plan.Origin = origin;
        plan.Span = span;
        plan.Limit = limit;
        plan.Valid = true;
    }
}
