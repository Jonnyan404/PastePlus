using System.Text.RegularExpressions;

namespace PastePlus.Core.Records;

/// <summary>
/// 找出文本里的第一个链接。mac 版用 NSDataDetector，这里用正则覆盖常见写法：
/// 带协议的 URL、www. 开头的地址、常见顶级域名的裸域名，以及邮箱。
/// </summary>
public static partial class UrlDetector
{
    private const string UrlChars = @"[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]";
    // .NET 的 \b 把汉字也当作单词字符，“访问https://…”会因此匹配失败，所以改用只看 ASCII 的边界。
    private const string Start = @"(?<![A-Za-z0-9])";
    private const string EmailStart = @"(?<![A-Za-z0-9._%+\-])";
    private const string BareStart = @"(?<![A-Za-z0-9.\-])";
    private const string End = @"(?![A-Za-z0-9])";

    // [GeneratedRegex] 让编译器在构建时生成匹配代码，比运行时解析正则更快，也兼容 AOT。
    [GeneratedRegex(
        @"(?<scheme>" + Start + @"(?>[a-zA-Z][a-zA-Z0-9+.\-]{0,31})://" + UrlChars + "+)" +
        @"|(?<www>" + Start + @"www\." + UrlChars + "+)" +
        @"|(?<email>" + EmailStart + @"(?>[A-Za-z0-9._%+\-]+)@(?>[A-Za-z0-9\-]+)(?:\.(?>[A-Za-z0-9\-]+))*\.[A-Za-z]{2,}" + End + ")" +
        @"|(?<bare>" + BareStart + @"(?>[A-Za-z0-9]+(?:\-+[A-Za-z0-9]+)*)(?:\.(?>[A-Za-z0-9]+(?:\-+[A-Za-z0-9]+)*))*" +
        @"\.(?:com|net|org|cn|io|dev|app|ai|co|me|top|xyz|info|edu|gov|tech|site|store)" + End + "(?:/" + UrlChars + "*)?)",
        RegexOptions.None,
        matchTimeoutMilliseconds: 100)]
    private static partial Regex LinkPattern();

    public static string? FirstUrl(string text)
    {
        Match match;
        try
        {
            match = LinkPattern().Match(text);
        }
        catch (RegexMatchTimeoutException)
        {
            return null;
        }
        if (!match.Success) return null;

        if (match.Groups["email"].Success) return "mailto:" + match.Value;

        var value = TrimTrailingPunctuation(match.Value);
        if (match.Groups["scheme"].Success) return value;
        return "http://" + value;
    }

    /// <summary>句末的标点、未配对的右括号不算链接的一部分。</summary>
    private static string TrimTrailingPunctuation(string value)
    {
        var end = value.Length;
        while (end > 0)
        {
            var c = value[end - 1];
            if (".,;:!?'\"".Contains(c))
            {
                end--;
                continue;
            }
            if (c == ')' && Count(value.AsSpan(0, end), '(') < Count(value.AsSpan(0, end), ')'))
            {
                end--;
                continue;
            }
            break;
        }
        return value[..end];
    }

    private static int Count(ReadOnlySpan<char> span, char target)
    {
        var count = 0;
        foreach (var c in span) if (c == target) count++;
        return count;
    }
}
