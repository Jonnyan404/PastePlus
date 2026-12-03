using PastePlus.Core.Settings;

namespace PastePlus.Core.Storage;

internal sealed record CleanupCandidate(
    string Id,
    long TextBytes,
    long ImageBytes,
    string? ImagePath,
    double CreatedAt,
    bool IsFavorite);

/// <summary>一次清理删掉了什么，用于在设置页提示用户。</summary>
public sealed record CleanupResult(int RecordCount, long TextBytes, long ImageBytes, string Reason)
{
    public static readonly CleanupResult None = new(0, 0, 0, "");
}

internal sealed record CleanupPlan(IReadOnlyList<string> Ids, IReadOnlyList<string> FreedImagePaths, CleanupResult Result);

/// <summary>
/// 计算按预算需要删除的记录，逐行移植自 mac 版 SQLiteDatabaseStore.cleanupPlan。
/// 顺序：保留天数 → 条数 → 文本总量 → 图片磁盘总量；收藏不占普通历史配额；
/// 共用的图片文件要等所有引用都删掉才释放。纯函数，不碰数据库，方便单测。
/// </summary>
internal static class CleanupPlanner
{
    /// <param name="all">全部记录，按 CreatedAt、Id 升序（最旧在前）。</param>
    public static CleanupPlan Plan(IReadOnlyList<CleanupCandidate> all, ClipboardHistoryLimits limits, double now)
    {
        var candidates = all.Where(c => !c.IsFavorite).ToList();
        var removedIds = new HashSet<string>();
        var removed = new List<CleanupCandidate>();
        var reasons = new List<string>();

        void Remove(CleanupCandidate candidate, string reason)
        {
            if (!removedIds.Add(candidate.Id)) return;
            removed.Add(candidate);
            if (reasons.Count == 0 || reasons[^1] != reason) reasons.Add(reason);
        }

        if (limits.RetentionDays > 0)
        {
            var cutoff = now - limits.RetentionDays * 86_400.0;
            foreach (var candidate in candidates.Where(c => c.CreatedAt < cutoff)) Remove(candidate, "保留时间");
        }

        var overCount = candidates.Count - removed.Count - limits.MaximumRecordCount;
        foreach (var candidate in candidates)
        {
            if (overCount <= 0) break;
            if (removedIds.Contains(candidate.Id)) continue;
            Remove(candidate, "记录条数");
            overCount--;
        }

        var remaining = candidates.Where(c => !removedIds.Contains(c.Id)).ToList();
        var textUsage = remaining.Sum(c => c.TextBytes);
        foreach (var candidate in remaining)
        {
            if (textUsage <= limits.MaximumTotalTextBytes) break;
            if (candidate.TextBytes <= 0) continue;
            Remove(candidate, "文本总量");
            textUsage -= candidate.TextBytes;
        }

        // 图片按文件分组：同一文件被多条记录引用时只算一次大小，删除时整组删。
        remaining = candidates.Where(c => !removedIds.Contains(c.Id)).ToList();
        var imageGroups = remaining
            .Where(c => c.ImagePath is not null)
            .GroupBy(c => c.ImagePath!)
            .Select(g => (Path: g.Key, Bytes: g.Max(c => c.ImageBytes), Members: g.OrderBy(c => c.CreatedAt).ThenBy(c => c.Id, StringComparer.Ordinal).ToList()))
            .OrderBy(g => g.Members[0].CreatedAt)
            .ThenBy(g => g.Members[0].Id, StringComparer.Ordinal)
            .ToList();
        var imageUsage = imageGroups.Sum(g => g.Bytes);
        foreach (var group in imageGroups)
        {
            if (imageUsage <= limits.MaximumImageDiskBytes) break;
            if (group.Bytes <= 0) continue;
            foreach (var member in group.Members) Remove(member, "图片磁盘总量");
            imageUsage -= group.Bytes;
        }

        // 只有某个文件的全部引用（包括收藏）都被删掉，才真正释放该文件。
        var referenceCount = all.Where(c => c.ImagePath is not null).GroupBy(c => c.ImagePath!).ToDictionary(g => g.Key, g => g.Count());
        var bytesByPath = all.Where(c => c.ImagePath is not null).GroupBy(c => c.ImagePath!).ToDictionary(g => g.Key, g => g.Max(c => c.ImageBytes));
        var freedPaths = removed
            .Where(c => c.ImagePath is not null)
            .GroupBy(c => c.ImagePath!)
            .Where(g => g.Count() == referenceCount[g.Key])
            .Select(g => g.Key)
            .ToList();

        var result = new CleanupResult(
            removed.Count,
            removed.Sum(c => c.TextBytes),
            freedPaths.Sum(p => bytesByPath[p]),
            string.Join("、", reasons));
        return new CleanupPlan(removed.Select(c => c.Id).ToList(), freedPaths, result);
    }
}
