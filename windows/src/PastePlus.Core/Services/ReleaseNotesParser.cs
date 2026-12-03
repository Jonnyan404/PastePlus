namespace PastePlus.Core.Services;

public sealed record ReleaseNoteSection(string Title, IReadOnlyList<string> Items);

/// <summary>
/// 解析更新源（releases.win.json）里的 Markdown 版本说明，供设置页内联展示。
/// </summary>
public static class ReleaseNotesParser
{
    public static IReadOnlyList<ReleaseNoteSection> ParseMarkdown(string? markdown)
    {
        if (string.IsNullOrWhiteSpace(markdown)) return [];

        var sections = new List<ReleaseNoteSection>();
        string? currentTitle = null;
        List<string> currentItems = [];

        void Flush()
        {
            if (currentItems.Count == 0) return;
            sections.Add(new ReleaseNoteSection(currentTitle ?? L("更新内容", "What's New"), currentItems));
            currentItems = [];
        }

        foreach (var rawLine in markdown.Replace("\r\n", "\n").Split('\n'))
        {
            var line = rawLine.Trim();
            if (line.Length == 0) continue;

            if (line.StartsWith('#'))
            {
                var heading = line.TrimStart('#').Trim();
                if (heading.Length == 0) continue;
                Flush();
                currentTitle = heading;
                continue;
            }

            if ((line.StartsWith("- ", StringComparison.Ordinal) || line.StartsWith("* ", StringComparison.Ordinal)) && line.Length > 2)
            {
                var item = line[2..].Trim();
                if (item.Length > 0) currentItems.Add(item);
                continue;
            }

            currentItems.Add(line);
        }

        Flush();
        return sections;
    }
}
