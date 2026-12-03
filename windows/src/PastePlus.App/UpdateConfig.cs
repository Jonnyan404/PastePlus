using PastePlus.Updates;

namespace PastePlus.App;

/// <summary>自动更新配置。</summary>
public static class UpdateConfig
{
    /// <summary>
    /// 更新索引所在目录，客户端会请求 {FeedUrl}releases.win.json 和 .sig。
    /// 调试时可以用环境变量 PASTEPLUS_UPDATE_URL 指向本机的临时服务器（见 README）。
    /// </summary>
    public static string FeedUrl =>
        Environment.GetEnvironmentVariable("PASTEPLUS_UPDATE_URL") is { Length: > 0 } url
            ? url
            : "https://akang.store/pasteplus/updates/windows/";

    /// <summary>
    /// 设为 1 / true / yes 时跳过后台定时更新检查（供 CI 回归脚本使用，避免临时 runner 污染正式更新源日志）。
    /// 仍创建 UpdateService 以保留设置页的「更新」控件。
    /// </summary>
    public static bool IsBackgroundCheckDisabled =>
        UpdateService.IsBackgroundCheckDisabled(Environment.GetEnvironmentVariable("PASTEPLUS_DISABLE_UPDATES"));

    /// <summary>
    /// 更新索引签名的 Ed25519 公钥（Base64）。在构建机上运行
    /// <c>dotnet run --project tools/PastePlus.FeedSigner -- keygen 私钥文件</c> 生成后填到这里。
    /// 留空时不检查更新。
    /// </summary>
    public const string PublicKey = "8mVFAzQYKvcPN7UBduJjk05UU6WMVpmpo/wtB0XvnAE=";

    public static string ChangelogBaseUrl => PastePlus.Core.Localization.AppLocalization.IsEnglish
        ? "https://pasteplus.akang.store/en/changelog"
        : "https://pasteplus.akang.store/changelog";

    public static Uri ChangelogUri(string? version = null) =>
        string.IsNullOrWhiteSpace(version)
            ? new Uri($"{ChangelogBaseUrl}?platform=windows")
            : new Uri($"{ChangelogBaseUrl}?platform=windows&v={Uri.EscapeDataString(version.Trim().TrimStart('v', 'V'))}");

    public static bool IsConfigured => PublicKey.Length > 0;
}
