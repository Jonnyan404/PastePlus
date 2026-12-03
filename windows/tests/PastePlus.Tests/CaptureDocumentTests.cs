using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class CaptureDocumentTests
{
    private static readonly CaptureAnnotation Line = new(CaptureTool.Line, new(0.1, 0.2), new(0.8, 0.9), 0xFF3B30, 3);

    [Fact]
    public void RecolorTargetsSelectedThenLatestAndIsUndoable()
    {
        var document = new CaptureDocument();
        var arrow = Line with { Tool = CaptureTool.Arrow, Id = Guid.NewGuid() };
        var rectangle = Line with { Tool = CaptureTool.Rectangle, Id = Guid.NewGuid() };
        document.Add(arrow);
        document.Add(rectangle);
        // 没有点选：改最新添加的那条。
        Assert.True(document.Recolor(null, 0x337AFF));
        Assert.Equal(0x337AFFu, document.Annotations[1].Color);
        Assert.Equal(0xFF3B30u, document.Annotations[0].Color);
        // 点选了某条：改它。
        Assert.True(document.Recolor(arrow.Id, 0x33C759));
        Assert.Equal(0x33C759u, document.Annotations[0].Color);
        // 每次改色一个撤销节点。
        document.Undo();
        Assert.Equal(0xFF3B30u, document.Annotations[0].Color);
        // 颜色相同、马赛克、点选的已不存在：不改。
        Assert.False(document.Recolor(rectangle.Id, 0x337AFF));
        Assert.False(document.Recolor(Guid.NewGuid(), 0xFFFFFF));
        document.Add(Line with { Tool = CaptureTool.Mosaic, Id = Guid.NewGuid() });
        Assert.False(document.Recolor(null, 0xFFFFFF));
    }

    [Fact]
    public void UndoRedoPreservesOrderAndNewStrokeDiscardsRedo()
    {
        var document = new CaptureDocument();
        var rectangle = Line with { Tool = CaptureTool.Rectangle };
        document.Add(Line);
        document.Add(rectangle);
        document.Undo();
        Assert.Equal(new[] { Line }, document.Annotations);
        document.Redo();
        Assert.Equal(new[] { Line, rectangle }, document.Annotations);
        document.Undo();
        document.Add(Line with { Color = 0xFFFFFF });
        Assert.False(document.CanRedo);
        document.Clear();
        document.Undo();
        document.Redo();
        Assert.Empty(document.Annotations);
    }

    [Fact]
    public void EmptyDraftDoesNotDiscardRedoAndTextPreservesPastedContent()
    {
        var document = new CaptureDocument();
        document.Add(Line);
        document.Undo();
        document.Add(Line with { End = Line.Start });
        document.Add(Line with { Tool = CaptureTool.Text, Text = " \n " });
        Assert.True(document.CanRedo);
        document.Add(Line with { Tool = CaptureTool.Text, Text = "中文\n粘贴内容" });
        Assert.Equal("中文\n粘贴内容", Assert.Single(document.Annotations).Text);
    }

    [Fact]
    public void CoordinatesClampToCropAndArrowHeadUsesPhysicalAspectRatio()
    {
        Assert.Equal(new CapturePoint(0, 1), CapturePoint.Inside(-10, 300, 200, 100));
        Assert.Equal(new CapturePoint(0.5, 0.5), CapturePoint.Inside(100, 50, 200, 100));
        var arrow = Line with { Tool = CaptureTool.Arrow, Start = new(0, 0.5), End = new(1, 0.5) };
        var head = arrow.ArrowHead(200, 100)!.Value;
        Assert.Equal(189.5, head.Shaft.X, 5);
        Assert.Equal(50, head.Shaft.Y, 5);
        Assert.Equal(head.Left.Y - 50, 50 - head.Right.Y, 5);
        Assert.Null((arrow with { End = arrow.Start }).ArrowHead(200, 100));
        Assert.True((arrow with { End = new(0.01, 0.5) }).ArrowHead(200, 100)!.Value.Shaft.X >= 0);
    }

    [Fact]
    public void AllToolsShareNumberingAndDeletionUndoRestoresNumbers()
    {
        var document = new CaptureDocument();
        Assert.Equal(1, document.NextNumber);
        foreach (var tool in new[] { CaptureTool.Rectangle, CaptureTool.Line, CaptureTool.Arrow, CaptureTool.Text })
            document.Add(Line with { Id = Guid.NewGuid(), Tool = tool, Text = "步骤", SequenceNumber = document.NextNumber });
        var original = document.Annotations.ToArray();
        document.Add(Line with { Id = Guid.NewGuid() });
        document.Delete(original[1].Id);
        Assert.Equal(new int?[] { 1, 2, 3, null }, document.Annotations.Select(annotation => annotation.SequenceNumber));
        Assert.Equal(4, document.NextNumber);
        document.Undo();
        Assert.Equal(new int?[] { 1, 2, 3, 4, null }, document.Annotations.Select(annotation => annotation.SequenceNumber));
        document.Redo();
        Assert.DoesNotContain(document.Annotations, annotation => annotation.Id == original[1].Id);
        Assert.Equal("① 步骤", (original[3] with { SequenceNumber = 1 }).DisplayText);
        Assert.Equal("⑳", CaptureAnnotation.SequenceLabel(20));
        Assert.Equal("(21)", CaptureAnnotation.SequenceLabel(21));
    }

    [Fact]
    public void EditingAndMovingAreSingleUndoStepsAndNoOpPreservesRedo()
    {
        var document = new CaptureDocument();
        document.Add(Line);
        var edited = Line with { Tool = CaptureTool.Text, Text = "中文\n第二行", SequenceNumber = 1 };
        document.Replace(edited);
        document.Undo();
        Assert.Equal(Line, Assert.Single(document.Annotations));
        document.Replace(Line);
        Assert.True(document.CanRedo);
        document.Redo();
        var moved = edited.Moved(2, -2);
        Assert.Equal(1, moved.End.X, 6);
        Assert.Equal(0, moved.Start.Y, 6);
        Assert.Equal(edited.Id, moved.Id);
        document.Replace(moved);
        document.Undo();
        Assert.Equal(edited, Assert.Single(document.Annotations));
    }

    [Fact]
    public void RoundedRectangleAndBadgeUseMacGeometry()
    {
        var rectangle = Line with { Tool = CaptureTool.Rectangle, CornerRadius = 40 };
        Assert.Equal(35, rectangle.RectangleRadius(200, 100), 6);
        var badge = CaptureSequenceBadge.For(Line with { Start = new(0.5, 0.5) }, 600, 400);
        Assert.Equal(12.8, badge.FontSize, 6);
        Assert.True(badge.CenterY < 200);
        Assert.True(CaptureSequenceBadge.For(Line with { Start = new(0.5, 0) }, 600, 400).CenterY > 0);
        var numbered = Line with { SequenceNumber = 1 };
        var numberedBadge = CaptureSequenceBadge.For(numbered, 600, 400);
        Assert.True(numbered.Hits(new(numberedBadge.CenterX / 600, numberedBadge.CenterY / 400), 600, 400, 2));
        Assert.True(rectangle.Hits(new(0.1, 0.5), 200, 100, 3));
        Assert.False(rectangle.Hits(new(0.45, 0.55), 200, 100, 3));
        Assert.False(Line.Hits(new(0.8, 0.2), 1000, 100, 4));
    }

    [Fact]
    public void TextBoundsMoveInsideCropAndRejectOverflow()
    {
        var width = CaptureTextBounds.AvailableWidth(390, 400);
        Assert.Equal(160, width);
        var bounds = CaptureTextBounds.Place(new(390, 290), 400, 300, width, 80);
        Assert.Equal(new CaptureTextBounds(232, 215, 160, 80), bounds);
        Assert.True(bounds.Fits(400, 300));
        Assert.False(CaptureTextBounds.Place(new(0, 0), 100, 30, 84, 50).Fits(100, 30));
        Assert.Equal(24, CaptureTextBounds.AvailableWidth(35, 40));
    }

    [Fact]
    public void ResizingSelectionRebasesUndoAndRedoWithoutChangingPixelPositions()
    {
        var document = new CaptureDocument();
        var pen = Line with { Tool = CaptureTool.Pen, Points = [new(0.1, 0.2), new(0.8, 0.9)], CornerRadius = 8, SequenceNumber = 1 };
        document.Add(pen);
        var edited = pen with { Color = 0xFFFFFF };
        document.Replace(edited);
        var text = Line with { Id = Guid.NewGuid(), Tool = CaptureTool.Text, Text = "测试", SequenceNumber = 2 };
        document.Add(text);
        document.Undo();
        document.Undo();
        document.Rebase(new(10, 20, 100, 100), new(0, 0, 200, 200));
        var resized = Assert.Single(document.Annotations);
        Assert.Equal(new CapturePoint(0.1, 0.2), resized.Start);
        Assert.Equal(new CapturePoint(0.45, 0.55), resized.End);
        Assert.Equal(new CapturePoint(0.45, 0.55), resized.Points[1]);
        Assert.Equal(3, resized.Size);
        Assert.Equal(8, resized.CornerRadius);
        document.Redo();
        Assert.Equal(0xFFFFFFu, Assert.Single(document.Annotations).Color);
        document.Redo();
        Assert.Equal(text.Id, document.Annotations[1].Id);
        Assert.Equal(new CapturePoint(0.1, 0.2), document.Annotations[1].Start);
        document.Undo(); document.Undo(); document.Undo();
        Assert.Empty(document.Annotations);
        document.Redo();
        Assert.Equal(pen.Id, Assert.Single(document.Annotations).Id);
        document.Rebase(new(0, 0, 200, 200), new(40, 60, 20, 20));
        Assert.Equal(new CapturePoint(-1, -1), Assert.Single(document.Annotations).Start);
        document.Undo(); document.Redo();
        Assert.Equal(new CapturePoint(-1, -1), Assert.Single(document.Annotations).Start);
    }

    [Fact]
    public void MovingSelectionPreservesSizeAndClampsToImageBounds()
    {
        var region = new CaptureRegion(10, 20, 100, 80);
        Assert.Equal(new CaptureRegion(40, 60, 100, 80), region.Moved(30, 40, 200, 150));
        Assert.Equal(new CaptureRegion(100, 70, 100, 80), region.Moved(500, 500, 200, 150));
        Assert.Equal(new CaptureRegion(0, 0, 100, 80), region.Moved(-500, -500, 200, 150));
        Assert.Equal(region, region.Moved(0, 0, 200, 150));
    }
}
