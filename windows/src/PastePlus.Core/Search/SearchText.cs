using System.Text;

namespace PastePlus.Core.Search;

/// <summary>搜索用的文本归一化与模糊匹配，对应 mac 版 normalizeSearch 和 FuzzySearch。</summary>
public static class SearchText
{
    /// <summary>忽略大小写和变音符号（é → e、ß → ss），去掉空格、换行、制表符、回车。</summary>
    /// <remarks>结果与 mac 版 String.folding(.caseInsensitive, .diacriticInsensitive) 对齐，见单元测试。</remarks>
    public static string Normalize(string value)
    {
        var decomposed = SanitizeSurrogates(value).Normalize(NormalizationForm.FormD);
        var builder = new StringBuilder(decomposed.Length);
        foreach (var c in decomposed)
        {
            if (c is ' ' or '\n' or '\t' or '\r') continue;
            // 只去掉拉丁、希腊、西里尔字母的组合变音符号；日文浊音符号等保持不变，与 macOS 一致。
            if (c is >= '̀' and <= 'ͯ') continue;
            if (c is 'ß' or 'ẞ')
            {
                builder.Append("ss");
                continue;
            }
            builder.Append(char.ToLowerInvariant(c));
        }
        // 重新组合，避免韩文、日文假名被分解后无法匹配。
        return builder.ToString().Normalize(NormalizationForm.FormC);
    }

    private static string SanitizeSurrogates(string value)
    {
        for (var i = 0; i < value.Length; i++)
        {
            var c = value[i];
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 < value.Length && char.IsLowSurrogate(value[i + 1]))
                {
                    i++;
                    continue;
                }
                return BuildSanitized(value, i);
            }
            if (char.IsLowSurrogate(c))
            {
                return BuildSanitized(value, i);
            }
        }
        return value;
    }

    private static string BuildSanitized(string value, int firstInvalidIndex)
    {
        var builder = new StringBuilder(value.Length);
        builder.Append(value, 0, firstInvalidIndex);
        for (var i = firstInvalidIndex; i < value.Length; i++)
        {
            var c = value[i];
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 < value.Length && char.IsLowSurrogate(value[i + 1]))
                {
                    builder.Append(c);
                    builder.Append(value[i + 1]);
                    i++;
                }
                else
                {
                    builder.Append('\uFFFD');
                }
            }
            else if (char.IsLowSurrogate(c))
            {
                builder.Append('\uFFFD');
            }
            else
            {
                builder.Append(c);
            }
        }
        return builder.ToString();
    }

    /// <summary>子序列匹配：query 的字符按顺序出现在 value 里即算命中（两者都应已归一化）。</summary>
    public static bool Matches(string query, string value)
    {
        var position = 0;
        foreach (var c in query)
        {
            var found = value.IndexOf(c, position);
            if (found < 0) return false;
            position = found + 1;
        }
        return true;
    }

    /// <summary>排序分组：0 完整命中，1 连续命中，2 子序列命中。</summary>
    public static int Rank(string query, string value) =>
        value == query ? 0 : value.Contains(query, StringComparison.Ordinal) ? 1 : 2;
}
