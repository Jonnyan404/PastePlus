namespace PastePlus.Core.Settings;

/// <summary>历史容量预算。默认值、上下限和校验规则照搬 mac 版 ClipboardHistoryLimits。</summary>
public sealed record ClipboardHistoryLimits
{
    private const long MB = 1024 * 1024;
    private const long GB = 1024 * MB;

    public static readonly ClipboardHistoryLimits Default = new();

    /// <summary>保留天数；0 表示不按时间清理。</summary>
    public int RetentionDays { get; init; } = 30;
    public int MaximumRecordCount { get; init; } = 10_000;
    public int MaximumTextItemBytes { get; init; } = (int)MB;
    public long MaximumTotalTextBytes { get; init; } = 64 * MB;
    public long MaximumImageBytes { get; init; } = 10 * MB;
    public long MaximumImagePixels { get; init; } = 40_000_000;
    public long MaximumImageDiskBytes { get; init; } = GB;

    public bool IsValid => ValidationError() is null;

    /// <summary>返回第一条不合法的原因，合法时返回 null。</summary>
    public string? ValidationError()
    {
        if (RetentionDays is < 0 or > 3_650) return L("保留时间超出允许范围。", "Retention period is out of range.");
        if (MaximumRecordCount is < 1 or > 100_000) return L("历史记录上限超出允许范围。", "History item limit is out of range.");
        if (MaximumTextItemBytes < MB || MaximumTextItemBytes > 64 * MB) return L("单条文本上限超出允许范围。", "Single text item size limit is out of range.");
        if (MaximumTotalTextBytes < 16 * MB || MaximumTotalTextBytes > 16 * GB) return L("文本总量上限超出允许范围。", "Total text size limit is out of range.");
        if (MaximumImageBytes < MB || MaximumImageBytes > 512 * MB) return L("单张图片上限超出允许范围。", "Single image size limit is out of range.");
        if (MaximumImagePixels < 1_000_000 || MaximumImagePixels > 250_000_000) return L("单张图片像素上限超出允许范围。", "Single image pixel limit is out of range.");
        if (MaximumImageDiskBytes < GB || MaximumImageDiskBytes > 1024 * GB) return L("图片磁盘总量超出允许范围。", "Total image disk limit is out of range.");
        if (MaximumTotalTextBytes < MaximumTextItemBytes) return L("文本总量上限必须不小于单条文本上限。", "Total text limit must be at least the single-item text limit.");
        if (MaximumImageDiskBytes < MaximumImageBytes) return L("图片磁盘总量必须不小于单张图片上限。", "Total image disk limit must be at least the single-image limit.");
        return null;
    }
}
