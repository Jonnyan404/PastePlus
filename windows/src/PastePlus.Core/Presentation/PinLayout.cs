namespace PastePlus.Core.Presentation;

public static class PinLayout
{
    public static double InitialZoom(int width, int height, int workWidth, int workHeight, double displayScale, bool originalSize)
    {
        if (originalSize) return 1;
        return Math.Min(1, Math.Min(Math.Min(520 * displayScale / width, 720 * displayScale / height),
            Math.Min((double)workWidth / width, (double)workHeight / height)));
    }
}
