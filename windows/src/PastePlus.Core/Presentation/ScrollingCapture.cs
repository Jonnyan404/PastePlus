namespace PastePlus.Core.Presentation;

// 长截图拼接：移植 mac ScrollingCaptureModels（PastePlusCore/ScrollingCaptureModels.swift）与
// ScrollingCaptureSession 的取帧规则。像素是 BGRA、自上而下、紧凑排列。

/// <summary>参数与 mac ScrollingCapturePolicy 相同。</summary>
public static class ScrollingCapturePolicy
{
    public const int MaxStrips = 512;
    public const int MaxOutputHeight = 16_384;
    /// <summary>对齐用的缩略宽度（多列行特征）。</summary>
    public const int FeatureDownsampleWidth = 96;
    public const double MinNovelFraction = 0.01;
    public const double MaxNovelFraction = 0.84;
    public const double MaxRowFeatureError = 12;
    public const double IdenticalRowFeatureError = 3.5;
    public const double MinPeakMargin = 0.8;
    public const double MinOverlapFraction = 0.16;
    public const int FeatureBandCount = 8;
}

/// <summary>一块 BGRA 像素（自上而下，紧凑）。</summary>
public sealed record ScrollingPixels(int Width, int Height, byte[] Bgra)
{
    public static ScrollingPixels From(ReadOnlySpan<byte> bgra, int width, int height) => new(width, height, bgra[..(width * height * 4)].ToArray());

    /// <summary>按列抽样缩到 <paramref name="targetWidth"/> 宽（行数不变），用来算行特征（mac makeRegistrationBuffer）。</summary>
    public static ScrollingPixels Registration(ReadOnlySpan<byte> bgra, int width, int height, int targetWidth = ScrollingCapturePolicy.FeatureDownsampleWidth)
    {
        var w = Math.Min(width, targetWidth);
        var result = new byte[w * height * 4];
        for (var y = 0; y < height; y++)
        {
            var row = y * width * 4;
            for (var x = 0; x < w; x++)
            {
                var source = row + Math.Min(width - 1, x * width / w) * 4;
                var target = (y * w + x) * 4;
                result[target] = bgra[source];
                result[target + 1] = bgra[source + 1];
                result[target + 2] = bgra[source + 2];
                result[target + 3] = 255;
            }
        }
        return new(w, height, result);
    }

    public ScrollingPixels Rows(int start, int count)
    {
        start = Math.Clamp(start, 0, Height);
        count = Math.Clamp(count, 0, Height - start);
        return new(Width, count, Bgra.AsSpan(start * Width * 4, count * Width * 4).ToArray());
    }

    public ScrollingPixels Top(int count) => Rows(0, count);

    public ScrollingPixels Bottom(int count) => Rows(Height - Math.Clamp(count, 0, Height), count);
}

/// <summary>每行多段亮度特征（mac ScrollingCaptureRowFeatures）：并排的聊天气泡也能分辨；空白行权重低。</summary>
public sealed class ScrollingRowFeatures
{
    private ScrollingRowFeatures(int height, int bands, double[] values, double[] weights)
    {
        Height = height;
        Bands = bands;
        Values = values;
        Weights = weights;
    }

    public int Height { get; }
    public int Bands { get; }
    public double[] Values { get; }
    public double[] Weights { get; }

    public static ScrollingRowFeatures Make(ScrollingPixels buffer, int bands = ScrollingCapturePolicy.FeatureBandCount)
    {
        var h = buffer.Height;
        var w = buffer.Width;
        var bandCount = Math.Max(2, bands);
        var values = new double[h * bandCount];
        var weights = new double[h];
        var bandWidth = Math.Max(1, w / bandCount);
        var pixels = buffer.Bgra;
        for (var y = 0; y < h; y++)
        {
            var rowBase = y * w * 4;
            double rowSum = 0, rowSumSquares = 0, rowCount = 0;
            for (var band = 0; band < bandCount; band++)
            {
                var x0 = band * bandWidth;
                var x1 = band == bandCount - 1 ? w : Math.Min(w, x0 + bandWidth);
                double sum = 0, n = 0;
                var step = Math.Max(1, (x1 - x0) / 8);
                for (var x = x0; x < x1; x += step)
                {
                    var i = rowBase + x * 4;
                    var luminance = 0.299 * pixels[i + 2] + 0.587 * pixels[i + 1] + 0.114 * pixels[i];
                    sum += luminance;
                    n++;
                    rowSum += luminance;
                    rowSumSquares += luminance * luminance;
                    rowCount++;
                }
                values[y * bandCount + band] = n > 0 ? sum / n : 0;
            }
            if (rowCount > 1)
            {
                var mean = rowSum / rowCount;
                weights[y] = Math.Min(1, Math.Max(0, rowSumSquares / rowCount - mean * mean) / 400);
            }
        }
        return new(h, bandCount, values, weights);
    }

    /// <summary>other[0..length) 对齐到 self[shift..shift+length) 的加权平均误差。</summary>
    public double MeanError(ScrollingRowFeatures other, int shift, int length)
    {
        if (Bands != other.Bands || shift < 0 || length <= 0 || shift + length > Height || length > other.Height) return 255;
        double sum = 0, weightSum = 0;
        for (var y = 0; y < length; y++)
        {
            var weight = 0.15 + 0.85 * Math.Max(Weights[shift + y], other.Weights[y]);
            var a = (shift + y) * Bands;
            var b = y * Bands;
            for (var band = 0; band < Bands; band++)
            {
                sum += weight * Math.Abs(Values[a + band] - other.Values[b + band]);
                weightSum += weight;
            }
        }
        return weightSum > 0 ? sum / weightSum : 255;
    }
}

public enum ScrollingAlignmentKind { Identical, Contained, ExtendDown, ExtendUp, Unmatched }

public readonly record struct ScrollingAlignment(ScrollingAlignmentKind Kind, int NovelRows = 0)
{
    public static readonly ScrollingAlignment Identical = new(ScrollingAlignmentKind.Identical);
    public static readonly ScrollingAlignment Contained = new(ScrollingAlignmentKind.Contained);
    public static readonly ScrollingAlignment Unmatched = new(ScrollingAlignmentKind.Unmatched);
    public static ScrollingAlignment Down(int rows) => new(ScrollingAlignmentKind.ExtendDown, rows);
    public static ScrollingAlignment Up(int rows) => new(ScrollingAlignmentKind.ExtendUp, rows);
}

/// <summary>两帧之间的上下位移（mac ScrollingCaptureOverlap）：由粗到细搜索，峰值不明显时只接受靠近当前末尾的结果。</summary>
public static class ScrollingOverlap
{
    public static ScrollingAlignment Align(ScrollingPixels canvas, ScrollingPixels next)
    {
        if (canvas.Width != next.Width || canvas.Height <= 8 || next.Height <= 8) return ScrollingAlignment.Unmatched;
        return AlignFeatures(ScrollingRowFeatures.Make(canvas), ScrollingRowFeatures.Make(next), canvas.Height, next.Height);
    }

    public static ScrollingAlignment AlignFeatures(ScrollingRowFeatures canvas, ScrollingRowFeatures next, int canvasHeight, int nextHeight,
        double maxFeatureError = ScrollingCapturePolicy.MaxRowFeatureError, double minNovelFraction = ScrollingCapturePolicy.MinNovelFraction,
        double maxNovelFraction = ScrollingCapturePolicy.MaxNovelFraction, double minPeakMargin = ScrollingCapturePolicy.MinPeakMargin,
        double minOverlapFraction = ScrollingCapturePolicy.MinOverlapFraction)
    {
        var hN = nextHeight;
        var hC = canvasHeight;
        var minOverlap = Math.Max(6, (int)Math.Ceiling(hN * minOverlapFraction));
        var maxNovel = Math.Max(minOverlap, (int)Math.Floor(hN * maxNovelFraction));
        var minNovel = Math.Max(1, (int)Math.Ceiling(hN * minNovelFraction));

        if (hC == hN && canvas.MeanError(next, 0, hN) <= ScrollingCapturePolicy.IdenticalRowFeatureError) return ScrollingAlignment.Identical;
        if (hC >= hN && canvas.MeanError(next, hC - hN, hN) <= ScrollingCapturePolicy.IdenticalRowFeatureError * 1.2) return ScrollingAlignment.Contained;

        // 搜索 next 顶部落在 canvas 的哪一行：向下滚动时这个偏移逐渐变大。
        var minOffset = -(hN - minOverlap);
        var maxOffset = hC - minOverlap;
        var bottomCenter = hC - hN;
        var coarseStep = Math.Max(1, (maxOffset - minOffset) / 320);
        var coarseOffsets = new HashSet<int>();
        for (var offset = minOffset; offset <= maxOffset; offset += coarseStep) coarseOffsets.Add(offset);
        coarseOffsets.Add(maxOffset);
        coarseOffsets.Add(Math.Min(Math.Max(bottomCenter, minOffset), maxOffset));

        var coarse = coarseOffsets.Select(offset => Score(offset, canvas, next, hC, hN, minOverlap, 128))
            .OfType<(int Offset, double Error)>().OrderBy(score => score.Error).ThenBy(score => score.Offset).ToList();
        if (coarse.Count == 0) return ScrollingAlignment.Unmatched;
        var refined = new HashSet<int>();
        foreach (var seed in coarse.Take(4))
        {
            for (var candidate = Math.Max(minOffset, seed.Offset - coarseStep); candidate <= Math.Min(maxOffset, seed.Offset + coarseStep); candidate++) refined.Add(candidate);
        }
        var matches = refined.Select(offset => Score(offset, canvas, next, hC, hN, minOverlap, 512))
            .OfType<(int Offset, double Error)>().OrderBy(score => score.Error).ThenBy(score => score.Offset).ToList();
        if (matches.Count == 0) return ScrollingAlignment.Unmatched;
        var best = matches[0];
        var distinct = Math.Max(3, hN / 100);
        var second = matches.Where(score => Math.Abs(score.Offset - best.Offset) >= distinct).Select(score => score.Error).DefaultIfEmpty(double.MaxValue).First();
        if (best.Error > maxFeatureError) return ScrollingAlignment.Unmatched;
        if (second < double.MaxValue && second - best.Error < minPeakMargin && best.Error > ScrollingCapturePolicy.IdenticalRowFeatureError * 1.8)
        {
            // 大片空白或重复内容，峰值不明显：只接受靠近当前末尾的结果。
            if (Math.Abs(best.Offset - (hC - hN)) > Math.Max(4, hN / 10)) return ScrollingAlignment.Unmatched;
        }

        var novelBottom = Math.Max(0, best.Offset + hN - hC);
        var novelTop = Math.Max(0, -best.Offset);
        if (novelBottom == 0 && novelTop == 0) return ScrollingAlignment.Contained;
        if (novelBottom >= minNovel && novelTop == 0 && novelBottom <= maxNovel) return ScrollingAlignment.Down(novelBottom);
        if (novelTop >= minNovel && novelBottom == 0 && novelTop <= maxNovel) return ScrollingAlignment.Up(novelTop);
        // 跳得太远（重叠不够）：拒绝，不硬接。
        if (novelBottom > maxNovel && novelTop == 0) return ScrollingAlignment.Unmatched;
        if (novelTop > maxNovel && novelBottom == 0) return ScrollingAlignment.Unmatched;
        if (novelBottom >= minNovel && novelBottom >= novelTop && novelBottom <= maxNovel) return ScrollingAlignment.Down(novelBottom);
        if (novelTop >= minNovel && novelTop <= maxNovel) return ScrollingAlignment.Up(novelTop);
        return ScrollingAlignment.Contained;
    }

    private static (int Offset, double Error)? Score(int offset, ScrollingRowFeatures canvas, ScrollingRowFeatures next, int canvasHeight, int nextHeight, int minimumOverlap, int sampleBudget)
    {
        var y0 = Math.Max(0, offset);
        var y1 = Math.Min(canvasHeight, offset + nextHeight);
        var overlap = y1 - y0;
        if (overlap < minimumOverlap) return null;
        var nextStart = y0 - offset;
        if (nextStart < 0 || nextStart + overlap > nextHeight) return null;
        return (offset, OverlapError(canvas, next, y0, nextStart, overlap, sampleBudget));
    }

    private static double OverlapError(ScrollingRowFeatures canvas, ScrollingRowFeatures next, int canvasStart, int nextStart, int length, int sampleBudget)
    {
        if (canvas.Bands != next.Bands || length <= 0) return 255;
        var bands = canvas.Bands;
        var stride = Math.Max(1, length / Math.Max(1, sampleBudget));
        double sum = 0, weightSum = 0;
        for (var i = 0; i < length; i += stride)
        {
            var cy = canvasStart + i;
            var ny = nextStart + i;
            var weight = 0.15 + 0.85 * Math.Max(canvas.Weights[cy], next.Weights[ny]);
            double rowError = 0;
            for (var band = 0; band < bands; band++) rowError += Math.Abs(canvas.Values[cy * bands + band] - next.Values[ny * bands + band]);
            // 每行误差封顶：固定的顶栏在真实位移处对不上，但不能压过正在移动的大部分内容。
            sum += Math.Min(rowError / bands, 30) * weight;
            weightSum += weight;
        }
        return weightSum > 0 ? sum / weightSum : 255;
    }

    /// <summary>
    /// 内容在动、底部却一直不动的行数（固定的底栏、输入框），最终长图里只保留一份（mac stationaryBottomRowCount）。
    /// </summary>
    public static int StationaryBottomRowCount(ScrollingPixels previous, ScrollingPixels next, double maximumFraction = 0.25, double rowErrorThreshold = 2.5, int minimumRows = 4)
    {
        if (previous.Width != next.Width || previous.Height != next.Height) return 0;
        var maximumRows = Math.Min(previous.Height, Math.Max(0, (int)Math.Floor(previous.Height * maximumFraction)));
        if (maximumRows < minimumRows) return 0;
        var count = 0;
        for (var offset = 0; offset < maximumRows; offset++)
        {
            var y = previous.Height - 1 - offset;
            double error = 0;
            for (var x = 0; x < previous.Width; x++)
            {
                var index = (y * previous.Width + x) * 4;
                for (var channel = 0; channel < 3; channel++) error += Math.Abs(previous.Bgra[index + channel] - next.Bgra[index + channel]);
            }
            if (error / (previous.Width * 3) > rowErrorThreshold) break;
            count++;
        }
        if (count < minimumRows) return 0;
        // 暂时空白的页边也会“不动”：只有有图案（文字、图标、边框）的区域才当作固定底栏。
        Span<int> minimum = [255, 255, 255];
        Span<int> maximum = [0, 0, 0];
        for (var y = previous.Height - count; y < previous.Height; y++)
        for (var x = 0; x < previous.Width; x++)
        {
            var index = (y * previous.Width + x) * 4;
            for (var channel = 0; channel < 3; channel++)
            {
                minimum[channel] = Math.Min(minimum[channel], previous.Bgra[index + channel]);
                maximum[channel] = Math.Max(maximum[channel], previous.Bgra[index + channel]);
            }
        }
        var range = Math.Max(maximum[0] - minimum[0], Math.Max(maximum[1] - minimum[1], maximum[2] - minimum[2]));
        return range >= 12 ? count : 0;
    }
}

/// <summary>一帧处理后的结果，界面据此更新提示。</summary>
public enum ScrollingStep { Waiting, Kept, CoverageGap, GapCleared, Limit }

/// <summary>
/// 长截图会话（mac ScrollingCaptureSession 的取帧规则）：只接受向下延伸；没对齐时不推进锚点，
/// 提示“滚动太快”，用户往回滚一点、重新对上后继续；固定底栏只保留最后一份；达到 512 段或 16384 像素高时停止。
/// </summary>
public sealed class ScrollingCaptureSession
{
    private readonly List<ScrollingPixels> _parts = [];
    private ScrollingPixels? _anchor;
    private ScrollingRowFeatures? _anchorFeatures;
    private ScrollingPixels? _footer;
    private int _fixedBottomRows;
    private bool _evaluatedFooter;
    private bool _reachedLimit;

    public ScrollingCaptureSession(int width, int height)
    {
        if (width < 8 || height < 16) throw new ArgumentException("长截图范围过小");
        Width = width;
        ViewHeight = height;
    }

    public int Width { get; }
    public int ViewHeight { get; }
    /// <summary>已经拼好的高度（含固定底栏）。</summary>
    public int Height { get; private set; }
    public int Strips { get; private set; }
    public bool CoverageGap { get; private set; }
    public bool Truncated { get; private set; }

    /// <summary>处理一帧（BGRA，选区大小）。</summary>
    public ScrollingStep Accept(ReadOnlySpan<byte> frame)
    {
        var registration = ScrollingPixels.Registration(frame, Width, ViewHeight);
        if (_anchor is null)
        {
            _anchor = registration;
            _anchorFeatures = ScrollingRowFeatures.Make(registration);
            _parts.Add(ScrollingPixels.From(frame, Width, ViewHeight));
            Strips = 1;
            Height = ViewHeight;
            return ScrollingStep.Kept;
        }
        ScrollingAlignment alignment;
        ScrollingRowFeatures? registrationFeatures = null;
        if (_anchor.Width != registration.Width || _anchor.Height <= 8 || registration.Height <= 8)
        {
            alignment = ScrollingAlignment.Unmatched;
        }
        else
        {
            registrationFeatures = ScrollingRowFeatures.Make(registration);
            alignment = ScrollingOverlap.AlignFeatures(_anchorFeatures!, registrationFeatures, _anchor.Height, registration.Height);
        }
        switch (alignment.Kind)
        {
            case ScrollingAlignmentKind.ExtendDown:
                var (kept, limit, gap) = CommitDown(frame, registration, registrationFeatures!, alignment.NovelRows);
                if (limit) return ScrollingStep.Limit;
                if (gap && !CoverageGap) { CoverageGap = true; return ScrollingStep.CoverageGap; }
                if (!gap && CoverageGap) { CoverageGap = false; return kept ? ScrollingStep.Kept : ScrollingStep.GapCleared; }
                return kept ? ScrollingStep.Kept : ScrollingStep.Waiting;
            case ScrollingAlignmentKind.Identical or ScrollingAlignmentKind.Contained:
                // 锚点不动：每帧的小位移累积到够大再一起拼，不会每帧悄悄丢几行。
                if (CoverageGap) { CoverageGap = false; return ScrollingStep.GapCleared; }
                return ScrollingStep.Waiting;
            case ScrollingAlignmentKind.ExtendUp:
                // 只向下拼；往回滚只用来找回断档。
                return ScrollingStep.Waiting;
            default:
                // 没对上：不跨过没看到的部分推进锚点，等用户往回滚到重叠处。
                if (!CoverageGap) { CoverageGap = true; return ScrollingStep.CoverageGap; }
                return ScrollingStep.Waiting;
        }
    }

    private (bool Kept, bool Limit, bool Gap) CommitDown(ReadOnlySpan<byte> frame, ScrollingPixels registration, ScrollingRowFeatures registrationFeatures, int novelRows)
    {
        var remaining = ScrollingCapturePolicy.MaxOutputHeight - Height;
        if (remaining <= 0 || Strips >= ScrollingCapturePolicy.MaxStrips)
        {
            var first = !_reachedLimit;
            _reachedLimit = true;
            Truncated = true;
            return (false, first, false);
        }
        var candidate = ScrollingPixels.From(frame, Width, ViewHeight);
        if (!_evaluatedFooter)
        {
            _evaluatedFooter = true;
            var fixedRows = ScrollingOverlap.StationaryBottomRowCount(_anchor!, registration);
            if (fixedRows > 0 && fixedRows < candidate.Height)
            {
                _fixedBottomRows = fixedRows;
                _parts[0] = _parts[0].Top(_parts[0].Height - fixedRows);
                _footer = candidate.Bottom(fixedRows);
            }
        }
        else if (_fixedBottomRows > 0)
        {
            _footer = candidate.Bottom(_fixedBottomRows);
        }
        var contentEnd = candidate.Height - _fixedBottomRows;
        if (novelRows > contentEnd) return (false, false, true);
        var rows = Math.Min(Math.Min(novelRows, contentEnd), remaining);
        if (rows <= 0) return (false, false, false);
        _parts.Add(candidate.Rows(contentEnd - novelRows, rows));
        _anchor = registration;
        _anchorFeatures = registrationFeatures;
        Strips++;
        Height += rows;
        var limit = !_reachedLimit && (Strips >= ScrollingCapturePolicy.MaxStrips || Height >= ScrollingCapturePolicy.MaxOutputHeight);
        if (limit)
        {
            _reachedLimit = true;
            Truncated = novelRows > rows || Strips >= ScrollingCapturePolicy.MaxStrips;
        }
        return (true, limit, false);
    }

    private IEnumerable<ScrollingPixels> Pieces() => _footer is null ? _parts : _parts.Append(_footer);

    /// <summary>拼好的长图（BGRA）。</summary>
    public byte[] Compose(out int height)
    {
        height = Pieces().Sum(piece => piece.Height);
        var result = new byte[checked(Width * height * 4)];
        var offset = 0;
        foreach (var piece in Pieces())
        {
            Buffer.BlockCopy(piece.Bgra, 0, result, offset, piece.Bgra.Length);
            offset += piece.Bgra.Length;
        }
        for (var alpha = 3; alpha < result.Length; alpha += 4) result[alpha] = 255;
        return result;
    }

    /// <summary>直接从拼接段取小图做实时预览，不为预览反复分配整张长图。</summary>
    public (byte[] Pixels, int Width, int Height) Preview(int maximumWidth = 240, int maximumHeight = 320)
    {
        var pieces = Pieces().ToList();
        var total = pieces.Sum(piece => piece.Height);
        if (pieces.Count == 0 || total == 0) return (new byte[4], 1, 1);
        var scale = Math.Min(1, Math.Min(maximumWidth / (double)Width, maximumHeight / (double)Math.Max(1, total)));
        var width = Math.Max(1, (int)(Width * scale));
        var height = Math.Max(1, (int)(total * scale));
        var pixels = new byte[width * height * 4];
        var index = 0;
        var top = 0;
        for (var row = 0; row < height; row++)
        {
            var sourceRow = row * total / height;
            while (index < pieces.Count - 1 && sourceRow >= top + pieces[index].Height)
            {
                top += pieces[index].Height;
                index++;
            }
            var piece = pieces[index];
            var y = Math.Clamp(sourceRow - top, 0, piece.Height - 1);
            for (var column = 0; column < width; column++)
            {
                var target = (row * width + column) * 4;
                Buffer.BlockCopy(piece.Bgra, (y * Width + column * Width / width) * 4, pixels, target, 4);
                pixels[target + 3] = 255;
            }
        }
        return (pixels, width, height);
    }
}
