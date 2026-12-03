using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class CaptureSpatialIndexTests
{
    private static readonly CaptureRegion WindowBounds = new(100, 100, 800, 600);
    private static readonly CaptureWindowInfo Front = new(1, 10, new CaptureRegion(300, 300, 300, 300), []);
    private static readonly CaptureWindowInfo Back = new(2, 20, WindowBounds, []);

    private static CachedCaptureElement Node(CaptureRegion bounds, CaptureElementKind kind, int depth, bool leaf = false, bool enumerated = false) =>
        new(bounds, kind, depth, leaf, enumerated);

    [Fact]
    public void LookupResolvesTopmostWindowBeforeQueryingItsBucket()
    {
        var index = new CaptureSpatialIndex();
        // 后面的窗口在 (350, 350) 处有一个按钮，但被前面的窗口挡住了。
        index.AddRange(Back.Handle, [Node(new CaptureRegion(340, 340, 40, 20), CaptureElementKind.Preferred, 3, leaf: true)]);
        var occluded = index.Lookup([Front, Back], 350, 350);
        Assert.False(occluded.IsCovered);
        Assert.Empty(occluded.Candidates);
        Assert.Empty(index.Lookup([Front, Back], 150, 150).Candidates);
        // 没有窗口的地方视为已覆盖（全屏），不必派发识别。
        Assert.True(index.Lookup([Front, Back], 5, 5).IsCovered);
    }

    [Fact]
    public void LookupClipsToWindowAndOrdersSmallestDeepestFirst()
    {
        var index = new CaptureSpatialIndex();
        var button = new CaptureRegion(200, 200, 80, 30);
        var toolbar = new CaptureRegion(150, 190, 400, 50);
        var overflowing = new CaptureRegion(850, 600, 200, 200); // 伸出窗口右下角
        index.AddRange(Back.Handle,
        [
            Node(toolbar, CaptureElementKind.Container, 2),
            Node(button, CaptureElementKind.Preferred, 3, leaf: true),
            Node(overflowing, CaptureElementKind.Other, 2),
        ]);
        var result = index.LookupWindow(Back.Handle, Back.Bounds, 210, 210);
        Assert.True(result.IsCovered); // 落在原子叶子里
        Assert.Equal(new[] { button, toolbar }, result.Candidates.Select(candidate => candidate.Bounds));
        Assert.Equal(button, result.Preferred);

        var clipped = index.LookupWindow(Back.Handle, Back.Bounds, 860, 650);
        Assert.Equal(new CaptureRegion(850, 600, 50, 100), Assert.Single(clipped.Candidates).Bounds);
    }

    [Fact]
    public void ContainersAreRetainedForScrollHierarchyAndCoverageNeedsEnumeratedChildren()
    {
        var index = new CaptureSpatialIndex();
        var panel = new CaptureRegion(150, 150, 400, 300);
        var card = new CaptureRegion(200, 200, 200, 150);
        index.AddRange(Back.Handle,
        [
            Node(panel, CaptureElementKind.Container, 1),
            Node(card, CaptureElementKind.Container, 2),
        ]);
        // 卡片的子节点还没枚举过：指针在卡片空白处时不能断定没有更细的控件。
        var unexplored = index.LookupWindow(Back.Handle, Back.Bounds, 300, 300);
        Assert.False(unexplored.IsCovered);
        Assert.Equal(new[] { card, panel }, unexplored.Candidates.Select(candidate => candidate.Bounds));

        index.AddRange(Back.Handle, [Node(card, CaptureElementKind.Container, 2, enumerated: true)]);
        var explored = index.LookupWindow(Back.Handle, Back.Bounds, 300, 300);
        Assert.True(explored.IsCovered);
        // 层级栈要的容器仍在：卡片 → 面板 → 窗口 → 全屏。
        var hierarchy = CaptureSnapHierarchy.Build(explored.Candidates, explored.Preferred, [], Back.Bounds, new CaptureRegion(0, 0, 1920, 1080));
        Assert.Equal(4, hierarchy.Count);
        Assert.Equal(card, hierarchy.Current!.Value.Region);

        // 面板外圈（卡片之外）：最深的已知节点是面板，它还没展开过，不算覆盖；展开后才算。
        Assert.False(index.LookupWindow(Back.Handle, Back.Bounds, 520, 420).IsCovered);
        index.AddRange(Back.Handle, [Node(panel, CaptureElementKind.Container, 1, enumerated: true)]);
        Assert.True(index.LookupWindow(Back.Handle, Back.Bounds, 520, 420).IsCovered);
    }

    [Fact]
    public void ColdRootWithoutChildrenNeverCoversWindow()
    {
        // 回归（#16 阻断 1）：冷启动的 Chromium 窗口根节点没有子树时，只留下未展开的根节点，不能把整窗判成“已覆盖”，
        // 否则 250 / 650ms 的重试和之后所有悬停都不会再去查。
        var index = new CaptureSpatialIndex();
        index.AddRange(Back.Handle, [Node(WindowBounds, CaptureElementKind.Ignored, 0)]);
        var result = index.LookupWindow(Back.Handle, Back.Bounds, 400, 400);
        Assert.False(result.IsCovered);
        Assert.Empty(result.Candidates);
    }

    [Fact]
    public void WindowSizedUnexploredChildIsNotHiddenByExploredRoot()
    {
        // 回归（#16 阻断 2a）：根节点展开过，但下面整窗大小的文档 / 主窗格还没展开，指针在它里面时仍要去查。
        var index = new CaptureSpatialIndex();
        var document = new CaptureRegion(102, 120, 796, 578); // ≥ 92% 窗口面积，不作为候选返回
        index.AddRange(Back.Handle,
        [
            Node(WindowBounds, CaptureElementKind.Ignored, 0, enumerated: true),
            Node(document, CaptureElementKind.Container, 1),
        ]);
        var result = index.LookupWindow(Back.Handle, Back.Bounds, 400, 400);
        Assert.False(result.IsCovered);
        Assert.Empty(result.Candidates);

        index.AddRange(Back.Handle, [Node(document, CaptureElementKind.Container, 1, enumerated: true)]);
        Assert.True(index.LookupWindow(Back.Handle, Back.Bounds, 400, 400).IsCovered);
    }

    [Fact]
    public void ZeroPaddingWrapperChildIsTrackedSeparatelyFromItsParent()
    {
        // 回归（#16 阻断 2b）：同样大小、更深一层的包装容器（div / ContentPresenter）没展开时，父节点展开过也不算覆盖。
        var index = new CaptureSpatialIndex();
        var panel = new CaptureRegion(150, 150, 400, 300);
        index.AddRange(Back.Handle,
        [
            Node(panel, CaptureElementKind.Container, 1, enumerated: true),
            Node(panel, CaptureElementKind.Container, 2),
        ]);
        Assert.Equal(2, index.ElementCount(Back.Handle));
        Assert.False(index.LookupWindow(Back.Handle, Back.Bounds, 300, 300).IsCovered);

        index.AddRange(Back.Handle, [Node(panel, CaptureElementKind.Container, 2, enumerated: true)]);
        Assert.True(index.LookupWindow(Back.Handle, Back.Bounds, 300, 300).IsCovered);
    }

    [Fact]
    public void TruncatedBatchNeitherCompletesWindowNorMarksChildrenEnumerated()
    {
        // 回归（#16 阻断 3）：写入超过单窗上限时，丢掉的区域以后还要能查到。
        var index = new CaptureSpatialIndex(maximumElementsPerWindow: 3);
        var root = Node(WindowBounds, CaptureElementKind.Ignored, 0, enumerated: true);
        var list = Node(new CaptureRegion(150, 150, 300, 400), CaptureElementKind.Container, 1, enumerated: true);
        var first = Node(new CaptureRegion(160, 160, 100, 20), CaptureElementKind.Preferred, 2, leaf: true);
        var dropped = Node(new CaptureRegion(160, 400, 100, 20), CaptureElementKind.Preferred, 2, leaf: true);
        Assert.False(index.AddRange(Back.Handle, [root, list, first, dropped], markComplete: true));
        Assert.False(index.IsWindowComplete(Back.Handle));
        Assert.Equal(3, index.ElementCount(Back.Handle));
        // 被丢掉的那一项位置：父列表没被标成已展开，所以不算覆盖。
        Assert.False(index.LookupWindow(Back.Handle, Back.Bounds, 170, 405).IsCovered);
        // 留下来的原子叶子照样命中。
        Assert.True(index.LookupWindow(Back.Handle, Back.Bounds, 170, 165).IsCovered);
    }

    [Fact]
    public void CompleteWindowIsAlwaysCoveredAndSnapshotOwnershipIsExclusive()
    {
        var index = new CaptureSpatialIndex();
        Assert.True(index.TryBeginWindowSnapshot(Back.Handle));
        Assert.False(index.TryBeginWindowSnapshot(Back.Handle));
        index.AbortWindowSnapshot(Back.Handle);
        Assert.True(index.TryBeginWindowSnapshot(Back.Handle));

        Assert.False(index.LookupWindow(Back.Handle, Back.Bounds, 500, 500).IsCovered);
        Assert.True(index.AddRange(Back.Handle, [Node(new CaptureRegion(200, 200, 50, 50), CaptureElementKind.Preferred, 1, leaf: true)], markComplete: true));
        Assert.True(index.IsWindowComplete(Back.Handle));
        var blank = index.LookupWindow(Back.Handle, Back.Bounds, 500, 500);
        Assert.True(blank.IsCovered);
        Assert.True(blank.IsWindowComplete);
        Assert.Empty(blank.Candidates);
        Assert.False(index.TryBeginWindowSnapshot(Back.Handle));
        index.AbortWindowSnapshot(Back.Handle); // 完成的窗口不会被打回未完成
        Assert.True(index.IsWindowComplete(Back.Handle));
    }

    [Fact]
    public void AddRangeDeduplicatesMergesFlagsAndHonorsNodeCap()
    {
        var index = new CaptureSpatialIndex(maximumElementsPerWindow: 3);
        var rect = new CaptureRegion(200, 200, 40, 40);
        index.AddRange(Back.Handle, [Node(rect, CaptureElementKind.Preferred, 1)]);
        index.AddRange(Back.Handle, [Node(rect, CaptureElementKind.Preferred, 1, leaf: true)]);
        Assert.Equal(1, index.ElementCount(Back.Handle));
        var hit = index.LookupWindow(Back.Handle, Back.Bounds, 210, 210);
        Assert.Single(hit.Candidates);
        Assert.True(hit.IsCovered); // 合并后带上了原子叶子标记

        index.AddRange(Back.Handle,
        [
            Node(new CaptureRegion(300, 300, 40, 40), CaptureElementKind.Other, 1),
            Node(new CaptureRegion(400, 300, 40, 40), CaptureElementKind.Ignored, 1),
            Node(new CaptureRegion(500, 300, 40, 40), CaptureElementKind.Other, 1),
        ]);
        Assert.Equal(3, index.ElementCount(Back.Handle));
        Assert.Empty(index.LookupWindow(Back.Handle, Back.Bounds, 510, 310).Candidates);
        // 不当作元素的节点会存下来参与覆盖判断，但不作为候选返回。
        Assert.Empty(index.LookupWindow(Back.Handle, Back.Bounds, 410, 310).Candidates);

        index.Clear();
        Assert.Equal(0, index.ElementCount(Back.Handle));
        Assert.False(index.LookupWindow(Back.Handle, Back.Bounds, 210, 210).IsCovered);
    }

    [Fact]
    public void LookupAppliesDpiNormalizedMinimumSide()
    {
        var index = new CaptureSpatialIndex();
        var tiny = new CaptureRegion(200, 200, 10, 10);
        index.AddRange(Back.Handle, [Node(tiny, CaptureElementKind.Preferred, 2, leaf: true)]);
        Assert.Single(index.LookupWindow(Back.Handle, Back.Bounds, 205, 205, scale: 1.0).Candidates);
        Assert.Empty(index.LookupWindow(Back.Handle, Back.Bounds, 205, 205, scale: 2.0).Candidates);
    }
}
