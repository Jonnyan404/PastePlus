using System.Diagnostics;
using PastePlus.Core.Diagnostics;

namespace PastePlus.App.Services;

/// <summary>打开外部网页链接（如更新日志），只允许 http / https。</summary>
internal static class ExternalLinks
{
    public static bool IsTrustedChangelogUri(Uri uri) =>
        uri.Scheme == Uri.UriSchemeHttps
        && (uri.Host.Equals("pasteplus.akang.store", StringComparison.OrdinalIgnoreCase)
            || uri.Host.Equals("akang.store", StringComparison.OrdinalIgnoreCase));

    public static void Open(Uri uri)
    {
        if (uri.Scheme is not ("https" or "http")) return;
        try
        {
            Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        }
        catch (Exception error)
        {
            Log.Error($"打开外部链接失败：{uri.AbsoluteUri}", error);
        }
    }
}
