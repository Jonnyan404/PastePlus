namespace PastePlus.Core.Presentation;

/// <summary>
/// 冻结截屏期间缓存在内存中的一个无障碍树节点（纯值类型，不持有任何 COM / UIA / MSAA 句柄）。
/// 整窗大小的结构节点和不当作元素的节点（窗口、标题栏）也会存进来，只用来判断覆盖，不会作为候选返回。
/// </summary>
/// <param name="IsTerminalLeaf">原子控件（按钮、文字、输入框等），指针落在它里面时不必再往下查。</param>
/// <param name="ChildrenEnumerated">它的全部直接子节点都已经入缓存：指针落在它的空白处时也不必再查。</param>
public readonly record struct CachedCaptureElement(
    CaptureRegion Bounds,
    CaptureElementKind Kind,
    int Depth,
    bool IsTerminalLeaf = false,
    bool ChildrenEnumerated = false)
{
    public bool IsPreferred => Kind == CaptureElementKind.Preferred;
}

/// <summary>空间缓存单次命中的结果；<see cref="IsCovered"/> 为 true 时表示当前点已有完整几何覆盖，无需再跨进程查询。</summary>
public readonly record struct CaptureSpatialLookupResult(
    IReadOnlyList<CaptureElementCandidate> Candidates,
    CaptureRegion? Preferred,
    bool IsCovered,
    bool IsWindowComplete)
{
    public static CaptureSpatialLookupResult Miss { get; } = new(Array.Empty<CaptureElementCandidate>(), null, false, false);
    public static CaptureSpatialLookupResult CoveredEmpty { get; } = new(Array.Empty<CaptureElementCandidate>(), null, true, true);
}

/// <summary>
/// 冻结截屏会话内的界面元素空间缓存：按顶层窗口 HWND 分桶保存纯几何节点与语义角色，
/// 保留容器与叶子以支持即时悬停和滚轮层级切换，会话结束立即清空。
/// 查询入口 <see cref="Lookup"/> 先按 Z 序解析最上层窗口，再在其桶内命中并裁进窗口边界，保证遮挡关系准确。
/// </summary>
/// <remarks>
/// “已覆盖”的判定：窗口整棵树已快照完成；或指针下最深 / 最小的已知节点（面积相同取更深的，包括整窗大小的结构节点）
/// 是原子叶子、或它的直接子节点已经全部枚举过——此时不可能还有更细的未知节点包含指针。
/// 任何一批写入因为单窗上限被截断时，这批节点都不标记“子节点已枚举”，窗口也不标记完整，被丢掉的区域以后还会去查。
/// </remarks>
public sealed class CaptureSpatialIndex
{
    public const int DefaultMaximumElementsPerWindow = 1600;

    private readonly object _gate = new();
    private readonly int _maximumElementsPerWindow;
    private readonly Dictionary<nint, WindowBucket> _buckets = [];

    public CaptureSpatialIndex(int maximumElementsPerWindow = DefaultMaximumElementsPerWindow)
    {
        _maximumElementsPerWindow = Math.Max(1, maximumElementsPerWindow);
    }

    private sealed class WindowBucket
    {
        public readonly List<CachedCaptureElement> Elements = [];
        public readonly Dictionary<ElementKey, int> IndexByKey = [];
        public bool IsComplete;
        public bool SnapshotStarted;
    }

    /// <summary>同一位置、同一角色但层级不同的节点（零内边距的包装容器）分开存，各自记录是否展开过。</summary>
    private readonly record struct ElementKey(int X, int Y, int Width, int Height, CaptureElementKind Kind, int Depth);

    /// <summary>尝试占用窗口的整树快照，避免启动预热与首次悬停重复对同一窗口做 BFS。</summary>
    public bool TryBeginWindowSnapshot(nint windowHandle)
    {
        if (windowHandle == 0) return false;
        lock (_gate)
        {
            var bucket = GetOrCreateBucket(windowHandle);
            if (bucket.IsComplete || bucket.SnapshotStarted) return false;
            bucket.SnapshotStarted = true;
            return true;
        }
    }

    /// <summary>快照被取消（不是超出上限）时释放占用，下次还能重试。</summary>
    public void AbortWindowSnapshot(nint windowHandle)
    {
        if (windowHandle == 0) return;
        lock (_gate)
        {
            if (_buckets.TryGetValue(windowHandle, out var bucket) && !bucket.IsComplete) bucket.SnapshotStarted = false;
        }
    }

    public bool IsWindowComplete(nint windowHandle)
    {
        if (windowHandle == 0) return false;
        lock (_gate) return _buckets.TryGetValue(windowHandle, out var bucket) && bucket.IsComplete;
    }

    public int ElementCount(nint windowHandle)
    {
        if (windowHandle == 0) return 0;
        lock (_gate) return _buckets.TryGetValue(windowHandle, out var bucket) ? bucket.Elements.Count : 0;
    }

    /// <summary>
    /// 批量写入同一顶层窗口下探测到的节点；按 (Bounds, Kind, Depth) 去重、合并叶子 / 已展开标记，严格遵守单窗上限。
    /// 返回 false 表示这批有节点因为上限被丢弃：此时这批不会把任何节点标成已展开，也不会把窗口标成完整。
    /// </summary>
    public bool AddRange(nint windowHandle, IReadOnlyList<CachedCaptureElement>? elements, bool markComplete = false)
    {
        if (windowHandle == 0) return false;
        lock (_gate)
        {
            var bucket = GetOrCreateBucket(windowHandle);
            if (elements is null || elements.Count == 0)
            {
                if (markComplete) { bucket.IsComplete = true; bucket.SnapshotStarted = true; }
                return true;
            }
            var room = _maximumElementsPerWindow - bucket.Elements.Count;
            var incoming = 0;
            var seen = new HashSet<ElementKey>();
            for (var i = 0; i < elements.Count; i++)
            {
                var item = elements[i];
                if (!item.Bounds.IsValid) continue;
                var key = KeyOf(item);
                if (!bucket.IndexByKey.ContainsKey(key) && seen.Add(key)) incoming++;
            }
            var truncated = incoming > room;
            for (var i = 0; i < elements.Count; i++)
            {
                var item = elements[i];
                if (!item.Bounds.IsValid) continue;
                if (truncated) item = item with { ChildrenEnumerated = false };
                var key = KeyOf(item);
                if (bucket.IndexByKey.TryGetValue(key, out var existingIndex))
                {
                    var existing = bucket.Elements[existingIndex];
                    var merged = existing with
                    {
                        IsTerminalLeaf = existing.IsTerminalLeaf || item.IsTerminalLeaf,
                        ChildrenEnumerated = existing.ChildrenEnumerated || item.ChildrenEnumerated,
                    };
                    if (merged != existing) bucket.Elements[existingIndex] = merged;
                    continue;
                }
                if (bucket.Elements.Count >= _maximumElementsPerWindow) continue;
                bucket.IndexByKey[key] = bucket.Elements.Count;
                bucket.Elements.Add(item);
            }
            if (markComplete && !truncated)
            {
                bucket.IsComplete = true;
                bucket.SnapshotStarted = true;
            }
            return !truncated;
        }
    }

    /// <summary>先按 Z 序定位最上层顶层窗口（确保遮挡关系正确），再在对应窗口桶里命中元素；指针下没有窗口时视为已覆盖（全屏）。</summary>
    public CaptureSpatialLookupResult Lookup(IReadOnlyList<CaptureWindowInfo> windows, double x, double y, double scale = 1.0)
    {
        var topmost = CaptureElementPolicy.WindowAt(windows, x, y);
        if (topmost is null) return CaptureSpatialLookupResult.CoveredEmpty;
        return LookupWindow(topmost.Handle, topmost.Bounds, x, y, scale);
    }

    /// <summary>在指定顶层窗口的桶内命中；调用方负责保证该窗口就是指针下最上层的窗口。</summary>
    public CaptureSpatialLookupResult LookupWindow(nint windowHandle, CaptureRegion windowBounds, double x, double y, double scale = 1.0)
    {
        var normalizedScale = CaptureElementPolicy.NormalizeScale(scale);
        var minimumSide = CaptureElementPolicy.MinimumElementSidePixels(normalizedScale);
        List<CaptureElementCandidate>? matched = null;
        CachedCaptureElement? deepest = null;
        var deepestArea = long.MaxValue;
        bool isComplete;

        lock (_gate)
        {
            if (!_buckets.TryGetValue(windowHandle, out var bucket)) return CaptureSpatialLookupResult.Miss;
            isComplete = bucket.IsComplete;
            var elements = bucket.Elements;
            for (var i = 0; i < elements.Count; i++)
            {
                var el = elements[i];
                if (!CaptureElementPolicy.Contains(el.Bounds, x, y)) continue;
                // 覆盖判断看结构：整窗大小、不当作元素的节点都算，太小（不可能吸附）的不算。
                if (el.Bounds.Width >= minimumSide && el.Bounds.Height >= minimumSide)
                {
                    var area = (long)el.Bounds.Width * el.Bounds.Height;
                    if (deepest is not { } current || area < deepestArea || area == deepestArea && el.Depth > current.Depth)
                    {
                        deepest = el;
                        deepestArea = area;
                    }
                }
                if (el.Kind == CaptureElementKind.Ignored) continue;
                if (CaptureElementPolicy.Usable(el.Bounds, x, y, windowBounds, normalizedScale) is not { } clipped) continue;
                (matched ??= []).Add(new CaptureElementCandidate(clipped, el.Kind, el.Depth));
            }
        }

        var covered = isComplete || deepest is { } node && (node.IsTerminalLeaf || node.ChildrenEnumerated);
        if (matched is null) return new CaptureSpatialLookupResult(Array.Empty<CaptureElementCandidate>(), null, covered, isComplete);

        // 由小到大（同面积时更深的在前），与实时命中链“从深到浅”的顺序一致；同一矩形只留最深的一份。
        matched.Sort(static (a, b) =>
        {
            var areaCompare = ((long)a.Bounds.Width * a.Bounds.Height).CompareTo((long)b.Bounds.Width * b.Bounds.Height);
            return areaCompare != 0 ? areaCompare : b.Depth.CompareTo(a.Depth);
        });
        return new CaptureSpatialLookupResult(matched, CaptureElementPolicy.PickBest(matched), covered, isComplete);
    }

    public void Clear()
    {
        lock (_gate) _buckets.Clear();
    }

    private static ElementKey KeyOf(CachedCaptureElement item) =>
        new(item.Bounds.X, item.Bounds.Y, item.Bounds.Width, item.Bounds.Height, item.Kind, item.Depth);

    private WindowBucket GetOrCreateBucket(nint windowHandle)
    {
        if (!_buckets.TryGetValue(windowHandle, out var bucket))
            _buckets[windowHandle] = bucket = new WindowBucket();
        return bucket;
    }
}
