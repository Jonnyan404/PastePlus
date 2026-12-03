namespace PastePlus.Core.Models;

public sealed record TodoRecord
{
    public const string DefaultCategory = "最近待办";

    public Guid Id { get; init; } = Guid.NewGuid();
    public required string Title { get; init; }
    public string Detail { get; init; } = "";
    public bool Completed { get; init; }
    public string Category { get; init; } = DefaultCategory;
    public string? Link { get; init; }
    public string Priority { get; init; } = "normal";
    public DateTimeOffset? Due { get; init; }
    public Guid? SourceId { get; init; }
    public DateTimeOffset Created { get; init; } = DateTimeOffset.UtcNow;

    public bool IsToday(DateTimeOffset now) => Due?.LocalDateTime.Date == now.LocalDateTime.Date;

    public static string DisplayCategory(string? category)
    {
        var trimmed = category?.Trim() ?? "";
        if (trimmed.Length == 0 || trimmed == DefaultCategory)
            return L("最近待办", "Recent Todos");
        return trimmed;
    }

    public static string NormalizeCategory(string? category)
    {
        var trimmed = category?.Trim() ?? "";
        if (trimmed.Length == 0
            || trimmed == DefaultCategory
            || trimmed.Equals("Recent Todos", StringComparison.OrdinalIgnoreCase))
            return DefaultCategory;
        return trimmed;
    }
}

public sealed record QrRecord(Guid Id, string Content, string ImagePath, Guid? SourceId, DateTimeOffset Created);
