namespace PastePlus.Core.Services;

/// <summary>
/// 判断本次启动是否应该弹出“已更新到 vX.Y.Z”通知。
/// 覆盖空闲自动更新（带 --updated）、手动重启更新、退出后静默安装以及覆盖安装。
/// </summary>
public static class UpdateAnnouncementPolicy
{
    public static bool ShouldAnnounceUpdate(string? previousVersion, string currentVersion, bool launchedWithUpdatedFlag)
    {
        if (launchedWithUpdatedFlag) return true;
        if (string.IsNullOrWhiteSpace(previousVersion) || string.IsNullOrWhiteSpace(currentVersion)) return false;
        return CompareVersions(currentVersion, previousVersion) > 0;
    }

    public static int CompareVersions(string left, string right)
    {
        var (lMaj, lMin, lPat) = ParseSemver(left);
        var (rMaj, rMin, rPat) = ParseSemver(right);
        if (lMaj != rMaj) return lMaj.CompareTo(rMaj);
        if (lMin != rMin) return lMin.CompareTo(rMin);
        return lPat.CompareTo(rPat);
    }

    private static (int Major, int Minor, int Patch) ParseSemver(string text)
    {
        var clean = text.Trim().TrimStart('v', 'V');
        var dash = clean.IndexOf('-');
        if (dash >= 0) clean = clean[..dash];
        var parts = clean.Split('.');
        var major = parts.Length > 0 && int.TryParse(parts[0], out var a) ? a : 0;
        var minor = parts.Length > 1 && int.TryParse(parts[1], out var b) ? b : 0;
        var patch = parts.Length > 2 && int.TryParse(parts[2], out var c) ? c : 0;
        return (major, minor, patch);
    }
}
