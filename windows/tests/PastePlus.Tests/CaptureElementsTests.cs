using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class CaptureElementsTests
{
    private static readonly CaptureRegion Window = new(100, 100, 800, 600);

    [Fact]
    public void WindowAtPicksTopmostInZOrder()
    {
        var front = new CaptureWindowInfo(1, 10, new CaptureRegion(200, 200, 300, 300), []);
        var back = new CaptureWindowInfo(2, 20, Window, []);
        Assert.Same(front, CaptureElementPolicy.WindowAt([front, back], 250, 250));
        Assert.Same(back, CaptureElementPolicy.WindowAt([front, back], 150, 150));
        Assert.Null(CaptureElementPolicy.WindowAt([front, back], 10, 10));
    }

    [Fact]
    public void DeepestChildFollowsTopSiblingAndSkipsWindowSizedHosts()
    {
        // 0：铺满窗口的客户区宿主；1、2：宿主里叠在一起的两个面板（1 在上）；3：面板 1 里的按钮。
        var window = new CaptureWindowInfo(1, 10, Window,
        [
            new CaptureChildWindow(11, -1, Window),
            new CaptureChildWindow(12, 0, new CaptureRegion(150, 150, 300, 300)),
            new CaptureChildWindow(13, 0, new CaptureRegion(150, 150, 500, 400)),
            new CaptureChildWindow(14, 1, new CaptureRegion(200, 200, 80, 30)),
        ]);
        Assert.Equal((14, new CaptureRegion(200, 200, 80, 30)), CaptureElementPolicy.DeepestChild(window, 210, 210));
        Assert.Equal((12, new CaptureRegion(150, 150, 300, 300)), CaptureElementPolicy.DeepestChild(window, 400, 400));
        Assert.Equal((13, new CaptureRegion(150, 150, 500, 400)), CaptureElementPolicy.DeepestChild(window, 600, 500));
        // 只落在宿主上：用宿主做命中，但宿主和整窗一样大，不当作吸附结果。
        Assert.Equal((11, (CaptureRegion?)null), CaptureElementPolicy.DeepestChild(window, 850, 650));
        Assert.Equal((0, (CaptureRegion?)null), CaptureElementPolicy.DeepestChild(new CaptureWindowInfo(1, 10, Window, []), 300, 300));
    }

    [Fact]
    public void UsableRejectsTinyWindowSizedAndMissedRegionsAndClipsToWindow()
    {
        Assert.Null(CaptureElementPolicy.Usable(new CaptureRegion(200, 200, 5, 40), 202, 210, Window));
        Assert.Null(CaptureElementPolicy.Usable(new CaptureRegion(100, 100, 790, 590), 300, 300, Window));
        Assert.Null(CaptureElementPolicy.Usable(new CaptureRegion(200, 200, 50, 50), 300, 300, Window));
        Assert.Equal(new CaptureRegion(800, 650, 100, 50), CaptureElementPolicy.Usable(new CaptureRegion(800, 650, 200, 200), 850, 680, Window));
    }

    [Fact]
    public void PickBestMatchesMacPreference()
    {
        var text = new CaptureElementCandidate(new CaptureRegion(1, 1, 10, 10), CaptureElementKind.LeafText);
        var button = new CaptureElementCandidate(new CaptureRegion(0, 0, 40, 20), CaptureElementKind.Preferred);
        var group = new CaptureElementCandidate(new CaptureRegion(0, 0, 200, 200), CaptureElementKind.Container);
        var other = new CaptureElementCandidate(new CaptureRegion(0, 0, 100, 100), CaptureElementKind.Other);
        Assert.Equal(button.Bounds, CaptureElementPolicy.PickBest([text, group, button]));
        Assert.Equal(other.Bounds, CaptureElementPolicy.PickBest([text, group, other]));
        Assert.Equal(group.Bounds, CaptureElementPolicy.PickBest([text, group]));
        Assert.Equal(text.Bounds, CaptureElementPolicy.PickBest([text]));
        Assert.Null(CaptureElementPolicy.PickBest([]));
    }

    [Theory]
    [InlineData(0x09, CaptureElementKind.Ignored)]   // ROLE_SYSTEM_WINDOW
    [InlineData(0x02, CaptureElementKind.Ignored)]   // ROLE_SYSTEM_MENUBAR
    [InlineData(0x2B, CaptureElementKind.Preferred)] // ROLE_SYSTEM_PUSHBUTTON
    [InlineData(0x1E, CaptureElementKind.Preferred)] // ROLE_SYSTEM_LINK
    [InlineData(0x2A, CaptureElementKind.Preferred)] // ROLE_SYSTEM_TEXT（可编辑）
    [InlineData(0x22, CaptureElementKind.Preferred)] // ROLE_SYSTEM_LISTITEM
    [InlineData(0x0F, CaptureElementKind.Container)] // ROLE_SYSTEM_DOCUMENT
    [InlineData(0x14, CaptureElementKind.Container)] // ROLE_SYSTEM_GROUPING
    [InlineData(0x29, CaptureElementKind.LeafText)]  // ROLE_SYSTEM_STATICTEXT
    [InlineData(0x11, CaptureElementKind.Other)]     // ROLE_SYSTEM_CHART
    public void MsaaRolesMapToMacRoleKinds(int role, CaptureElementKind kind) =>
        Assert.Equal(kind, CaptureElementPolicy.KindForMsaaRole(role));

    [Fact]
    public void ResolveTargetFollowsElementChildWindowFullScreenFallbackChain()
    {
        var screen = new CaptureRegion(0, 0, 1920, 1080);
        var element = new CaptureRegion(120, 120, 80, 32);
        var child = new CaptureRegion(110, 110, 200, 150);

        Assert.Equal(new CaptureSnapTarget(element, CaptureSnapTargetKind.Element), CaptureElementPolicy.ResolveTarget(element, child, Window, screen));
        Assert.Equal(new CaptureSnapTarget(child, CaptureSnapTargetKind.Element), CaptureElementPolicy.ResolveTarget(null, child, Window, screen));
        Assert.Equal(new CaptureSnapTarget(Window, CaptureSnapTargetKind.Window), CaptureElementPolicy.ResolveTarget(null, null, Window, screen));
        Assert.Equal(new CaptureSnapTarget(screen, CaptureSnapTargetKind.FullScreen), CaptureElementPolicy.ResolveTarget(null, null, null, screen));

        Assert.Equal(2.0, CaptureElementPolicy.CornerRadius(CaptureSnapTargetKind.Element));
        Assert.Equal(0.0, CaptureElementPolicy.CornerRadius(CaptureSnapTargetKind.Window));
        Assert.Equal(0.0, CaptureElementPolicy.CornerRadius(CaptureSnapTargetKind.FullScreen));
    }

    [Fact]
    public void ClampSnapDelayMsEnforcesBounds()
    {
        // 与 mac 一致：默认 0 ms 即时吸附，范围 0–1000 ms。
        Assert.Equal(0, CaptureElementPolicy.DefaultSnapDelayMs);
        Assert.Equal(0, CaptureElementPolicy.MinimumSnapDelayMs);
        Assert.Equal(0, CaptureElementPolicy.ClampSnapDelayMs(-20));
        Assert.Equal(0, CaptureElementPolicy.ClampSnapDelayMs(0));
        Assert.Equal(39, CaptureElementPolicy.ClampSnapDelayMs(39));
        Assert.Equal(240, CaptureElementPolicy.ClampSnapDelayMs(240));
        Assert.Equal(1000, CaptureElementPolicy.ClampSnapDelayMs(5000));
        Assert.InRange(CaptureElementPolicy.CoalesceIntervalMs, 16, 24);
    }

    [Fact]
    public void CaptureSnapMorphJumpsFirstThenInterpolatesRetargetsAndSettles()
    {
        var morph = new CaptureSnapMorph();
        var first = new CaptureSnapMorph.Target(100, 100, 200, 120, 2);
        var second = new CaptureSnapMorph.Target(300, 200, 600, 400, 0);
        var third = new CaptureSnapMorph.Target(0, 0, 1920, 1080, 0);

        // 首次设定目标直接到位，不飞入。
        var s0 = morph.SetTarget(first, 1.0, animationsEnabled: true);
        Assert.True(s0.Settled);
        Assert.Equal(100, s0.X);

        // 切换到第二个目标后平滑插值。
        var s1 = morph.SetTarget(second, 1.0, animationsEnabled: true);
        Assert.False(s1.Settled);
        var mid = morph.Evaluate(1.08)!.Value;
        Assert.False(mid.Settled);
        Assert.InRange(mid.X, 101, 299);
        Assert.InRange(mid.Width, 201, 599);

        // 飞行途中再次切换目标：连续不跳变，并最终收敛。
        var retargeted = morph.SetTarget(third, 1.08, animationsEnabled: true);
        Assert.False(retargeted.Settled);
        Assert.Equal(mid.X, retargeted.X, 3);
        var settled = morph.Evaluate(1.08 + CaptureSnapMorph.MaximumSettleSeconds + 0.01)!.Value;
        Assert.True(settled.Settled);
        Assert.Equal(0, settled.X);
        Assert.Equal(1920, settled.Width);

        // 系统关闭动画时直接跳到终点。
        var instant = morph.SetTarget(first, 2.0, animationsEnabled: false);
        Assert.True(instant.Settled);
        Assert.Equal(100, instant.X);
    }

    [Fact]
    public void CaptureSnapHierarchyBuildsSortedDedupedLevelsAndStepsWithoutWrap()
    {
        var screen = new CaptureRegion(0, 0, 1920, 1080);
        var button = new CaptureRegion(200, 200, 80, 32);
        var buttonDup = new CaptureRegion(201, 201, 79, 31);
        var panel = new CaptureRegion(150, 150, 300, 240);
        var nearWindow = new CaptureRegion(102, 102, 796, 596);
        var candidates = new[]
        {
            new CaptureElementCandidate(button, CaptureElementKind.Preferred),
            new CaptureElementCandidate(buttonDup, CaptureElementKind.LeafText),
            new CaptureElementCandidate(panel, CaptureElementKind.Container),
            new CaptureElementCandidate(nearWindow, CaptureElementKind.Container),
        };

        var hierarchy = CaptureSnapHierarchy.Build(candidates, button, [panel], Window, screen);
        // 4 个有效层级：button → panel → Window（吞并 nearWindow）→ FullScreen
        Assert.Equal(4, hierarchy.Count);
        Assert.Equal(0, hierarchy.SelectedIndex);
        Assert.Equal(new CaptureSnapTarget(button, CaptureSnapTargetKind.Element), hierarchy.Current);
        Assert.Equal(CaptureSnapTargetKind.Window, hierarchy.Levels[2].Kind);
        Assert.Equal(CaptureSnapTargetKind.FullScreen, hierarchy.Levels[3].Kind);

        Assert.False(hierarchy.Step(-1)); // 最小不再回绕
        Assert.True(hierarchy.Step(1));
        Assert.Equal(1, hierarchy.SelectedIndex);
        Assert.Equal(panel, hierarchy.Current!.Value.Region);
        Assert.True(hierarchy.Step(2));
        Assert.Equal(3, hierarchy.SelectedIndex);
        Assert.Equal(CaptureSnapTargetKind.FullScreen, hierarchy.Current!.Value.Kind);
        Assert.False(hierarchy.Step(1)); // 最大不再回绕
    }

    [Fact]
    public void CaptureSnapScrollAccumulatorHandlesThresholdIdleAndSignFlip()
    {
        var acc = new CaptureSnapScrollAccumulator();
        Assert.Equal(0, acc.Consume(60, 1.0));
        Assert.Equal(1, acc.Consume(60, 1.05));
        // 停顿超过 0.25s 清零残留
        Assert.Equal(0, acc.Consume(80, 1.40));
        Assert.Equal(0, acc.Consume(60, 1.80));
        // 反向立即清零
        Assert.Equal(0, acc.Consume(-60, 1.85));
        Assert.Equal(-1, acc.Consume(-60, 1.90));
        // 单次最多 2 级
        Assert.Equal(2, acc.Consume(480, 1.95));
    }
    [Fact]
    public void HitChildrenMatchesDeepestChildAndChildRegionsInOnePass()
    {
        var window = new CaptureWindowInfo(1, 10, Window,
        [
            new CaptureChildWindow(11, -1, Window),
            new CaptureChildWindow(12, 0, new CaptureRegion(150, 150, 300, 300)),
            new CaptureChildWindow(13, 0, new CaptureRegion(150, 150, 500, 400)),
            new CaptureChildWindow(14, 1, new CaptureRegion(200, 200, 80, 30)),
        ]);
        foreach (var (x, y) in new[] { (210.0, 210.0), (400.0, 400.0), (600.0, 500.0), (850.0, 650.0), (50.0, 50.0) })
        {
            var hit = CaptureElementPolicy.HitChildren(window, x, y);
            var deepest = CaptureElementPolicy.DeepestChild(window, x, y);
            Assert.Equal(deepest.Handle, hit.DeepestHandle);
            Assert.Equal(deepest.Region, hit.DeepestRegion);
            Assert.Equal(CaptureElementPolicy.ChildRegions(window, x, y), hit.Regions);
        }
        Assert.Equal([new CaptureRegion(150, 150, 300, 300), new CaptureRegion(200, 200, 80, 30)], CaptureElementPolicy.HitChildren(window, 210, 210).Regions);
    }

    [Fact]
    public void UsableMinimumSideScalesWithDisplayDpi()
    {
        // 6 逻辑像素：100% 下 6 物理像素即可，200% 下需要 12 物理像素（与 mac 的 6pt 语义一致）。
        var small = new CaptureRegion(200, 200, 10, 10);
        Assert.Equal(small, CaptureElementPolicy.Usable(small, 205, 205, Window, 1.0));
        Assert.Null(CaptureElementPolicy.Usable(small, 205, 205, Window, 2.0));
        Assert.Equal(12, CaptureElementPolicy.MinimumElementSidePixels(2.0));
        Assert.Equal(6, CaptureElementPolicy.MinimumElementSidePixels(0.5));
        Assert.Equal(6, CaptureElementPolicy.MinimumElementSidePixels(double.NaN));
    }

    [Fact]
    public void SnapHierarchyDedupTolerancesScaleWithDisplayDpi()
    {
        var screen = new CaptureRegion(0, 0, 3840, 2160);
        var window = new CaptureRegion(100, 100, 2000, 1500);
        var inner = new CaptureRegion(400, 400, 200, 100);
        var outer = new CaptureRegion(394, 394, 212, 112); // 每边多 6 物理像素
        var candidates = new[]
        {
            new CaptureElementCandidate(inner, CaptureElementKind.Preferred, 2),
            new CaptureElementCandidate(outer, CaptureElementKind.Container, 1),
        };
        // 100%：6px > 4px 容差，算两级；200%：容差 8px，合成一级并保留可操作控件。
        var regular = CaptureSnapHierarchy.Build(candidates, inner, [], window, screen, 1.0);
        var hiDpi = CaptureSnapHierarchy.Build(candidates, inner, [], window, screen, 2.0);
        Assert.Equal(4, regular.Count);
        Assert.Equal(3, hiDpi.Count);
        Assert.Equal(inner, hiDpi.Levels[0].Region);
        Assert.Equal(0, hiDpi.SelectedIndex);
    }

    [Fact]
    public void SnapHierarchyResortsAfterDedupAndPrefersPreferredRoleOnTies()
    {
        var screen = new CaptureRegion(0, 0, 1920, 1080);
        var a = new CaptureRegion(300, 300, 100, 100);
        var sameAsA = new CaptureRegion(300, 300, 100, 100);
        var nearWindow = new CaptureRegion(102, 102, 796, 596);
        var panel = new CaptureRegion(150, 150, 400, 300);
        var candidates = new[]
        {
            new CaptureElementCandidate(sameAsA, CaptureElementKind.Container, 3),
            new CaptureElementCandidate(a, CaptureElementKind.Preferred, 2),
            new CaptureElementCandidate(nearWindow, CaptureElementKind.Container, 0),
            new CaptureElementCandidate(panel, CaptureElementKind.Container, 1),
        };
        var hierarchy = CaptureSnapHierarchy.Build(candidates, null, [], Window, screen);
        // 面积相同时可操作控件在前；近整窗容器并进窗口后，整体仍按面积从小到大，全屏在最后。
        Assert.Equal(4, hierarchy.Count);
        Assert.Equal(a, hierarchy.Levels[0].Region);
        Assert.Equal(panel, hierarchy.Levels[1].Region);
        Assert.Equal(CaptureSnapTargetKind.Window, hierarchy.Levels[2].Kind);
        Assert.Equal(CaptureSnapTargetKind.FullScreen, hierarchy.Levels[3].Kind);
        for (var i = 1; i < hierarchy.Count - 1; i++)
            Assert.True((long)hierarchy.Levels[i - 1].Region.Width * hierarchy.Levels[i - 1].Region.Height <= (long)hierarchy.Levels[i].Region.Width * hierarchy.Levels[i].Region.Height);
        // 没有首选元素时落在窗口一级。
        Assert.Equal(2, hierarchy.SelectedIndex);
    }

    [Fact]
    public void CaptureSnapMorphUsesTighterSpringMatchingMac()
    {
        Assert.Equal(0.11, CaptureSnapMorph.Response);
        Assert.Equal(0.22, CaptureSnapMorph.MaximumSettleSeconds);
        var morph = new CaptureSnapMorph();
        morph.SetTarget(new CaptureSnapMorph.Target(0, 0, 100, 100, 0), 0, animationsEnabled: true);
        morph.SetTarget(new CaptureSnapMorph.Target(500, 500, 100, 100, 0), 0, animationsEnabled: true);
        var midway = morph.Evaluate(0.05)!.Value;
        Assert.False(midway.Settled);
        Assert.InRange(midway.X, 1, 499);
        Assert.True(morph.Evaluate(0.221)!.Value.Settled);
    }

    [Theory]
    [InlineData(50000, CaptureElementKind.Preferred)] // Button
    [InlineData(50004, CaptureElementKind.Preferred)] // Edit
    [InlineData(50005, CaptureElementKind.Preferred)] // Hyperlink
    [InlineData(50007, CaptureElementKind.Preferred)] // ListItem
    [InlineData(50020, CaptureElementKind.LeafText)]  // Text
    [InlineData(50026, CaptureElementKind.Container)] // Group
    [InlineData(50030, CaptureElementKind.Container)] // Document
    [InlineData(50033, CaptureElementKind.Container)] // Pane
    [InlineData(50032, CaptureElementKind.Ignored)]   // Window
    [InlineData(50037, CaptureElementKind.Ignored)]   // TitleBar
    [InlineData(50014, CaptureElementKind.Other)]     // ScrollBar
    public void UiaControlTypesMapToMacRoleKinds(int controlType, CaptureElementKind kind) =>
        Assert.Equal(kind, CaptureElementPolicy.KindForUiaControlType(controlType));

    [Fact]
    public void UiaLeafTypesStopDescentButCompositeItemsKeepGoing()
    {
        Assert.True(CaptureElementPolicy.IsLeafUiaControlType(50000));  // Button
        Assert.True(CaptureElementPolicy.IsLeafUiaControlType(50020));  // Text
        Assert.False(CaptureElementPolicy.IsLeafUiaControlType(50007)); // ListItem：里面可能还有按钮
        Assert.False(CaptureElementPolicy.IsLeafUiaControlType(50029)); // DataItem
        Assert.False(CaptureElementPolicy.IsLeafUiaControlType(50026)); // Group
        // 回归（#16 非阻断 3）：网页里的 <a> 卡片、带标题的图片要继续往里找（对齐 mac）。
        Assert.False(CaptureElementPolicy.IsLeafUiaControlType(50005)); // Hyperlink
        Assert.False(CaptureElementPolicy.IsLeafUiaControlType(50006)); // Image
        Assert.Equal(CaptureElementKind.Preferred, CaptureElementPolicy.KindForUiaControlType(50005));
        Assert.Equal(CaptureElementKind.Preferred, CaptureElementPolicy.KindForUiaControlType(50006));
    }

    [Fact]
    public void WindowClassHelpersRecognizeLazyAccessibilityAndRenderHosts()
    {
        Assert.True(CaptureElementPolicy.IsLazyAccessibilityWindowClass("Chrome_WidgetWin_1"));
        Assert.True(CaptureElementPolicy.IsLazyAccessibilityWindowClass("MozillaWindowClass"));
        Assert.False(CaptureElementPolicy.IsLazyAccessibilityWindowClass("Notepad"));
        Assert.False(CaptureElementPolicy.IsLazyAccessibilityWindowClass(null));
        Assert.True(CaptureElementPolicy.IsIgnoredChildWindowClass("Intermediate D3D Window"));
        Assert.True(CaptureElementPolicy.IsIgnoredChildWindowClass("Windows.UI.Input.InputSite.WindowClass"));
        Assert.True(CaptureElementPolicy.IsIgnoredChildWindowClass("Microsoft.UI.Content.DesktopChildSiteBridge"));
        Assert.False(CaptureElementPolicy.IsIgnoredChildWindowClass("Chrome_RenderWidgetHostHWND"));
    }
}
