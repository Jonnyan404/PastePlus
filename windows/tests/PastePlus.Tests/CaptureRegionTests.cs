using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class CaptureRegionTests
{
    [Fact]
    public void SelectionNormalizesReverseDragAndClampsToPixels()
    {
        Assert.Equal(new CaptureRegion(10, 20, 91, 81), CaptureRegion.FromDrag(100.2, 100.1, 10.5, 20.5, 200, 150));
        Assert.Equal(new CaptureRegion(0, 0, 200, 150), CaptureRegion.FromDrag(-20, -10, 500, 400, 200, 150));
        Assert.False(CaptureRegion.FromDrag(1, 1, 1, 1, 200, 150).IsValid);
        Assert.True(CaptureRegion.FromDrag(0, 0, 2, 2, 200, 150).IsValid);
    }
}
