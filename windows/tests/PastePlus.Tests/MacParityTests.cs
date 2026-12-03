using PastePlus.Core.Models;
using PastePlus.Core.Records;
using PastePlus.Core.Search;

namespace PastePlus.Tests;

/// <summary>
/// 与 mac 版逐项对齐的测试。期望值来自在 macOS 上运行 Swift 原实现
/// （CryptoKit、String.folding、NSDataDetector）得到的结果。
/// </summary>
public class MacParityTests
{
    [Theory]
    [InlineData(ClipboardKind.Text, "hello", "306f89347195cc05509ddca47462e259aac6fd01943d2557004ea6f26370cd58")]
    [InlineData(ClipboardKind.Link, "https://example.com", "5ece63d92f1ad46f34d14a745787648c7f74c4e095095366968e1a6387ceeebf")]
    public void ContentHashMatchesMac(ClipboardKind kind, string content, string expected)
    {
        Assert.Equal(expected, ContentHasher.Hash(kind, System.Text.Encoding.UTF8.GetBytes(content)));
    }

    [Fact]
    public void ImageHashMatchesMac()
    {
        Assert.Equal(
            "1b91e2105a1a014f55e1038235f53eae70458235d3f37da8672b563a21c04929",
            ContentHasher.Hash(ClipboardKind.Image, [1, 2, 3]));
    }

    [Theory]
    [InlineData("Hello World", "helloworld")]
    [InlineData("Café Déjà Vu", "cafedejavu")]
    [InlineData("中文 搜索\t测试\n", "中文搜索测试")]
    [InlineData("ÀÉÎÕÜ", "aeiou")]
    [InlineData("Straße", "strasse")]
    [InlineData("ＡＢＣ全角", "ａｂｃ全角")]
    [InlineData("가나다", "가나다")]
    [InlineData("がぎぐ", "がぎぐ")]
    [InlineData("Tab\tNew\nLine\rEnd", "tabnewlineend")]
    public void SearchNormalizationMatchesMac(string input, string expected)
    {
        Assert.Equal(expected, SearchText.Normalize(input));
    }

    [Theory]
    [InlineData("see https://example.com/path?q=1.", "https://example.com/path?q=1")]
    [InlineData("www.apple.com is here", "http://www.apple.com")]
    [InlineData("go to example.com now", "http://example.com")]
    [InlineData("mail me@example.com", "mailto:me@example.com")]
    [InlineData("ftp://files.example.net/x", "ftp://files.example.net/x")]
    [InlineData("github.com/user/repo", "http://github.com/user/repo")]
    [InlineData("http://localhost:8080/a", "http://localhost:8080/a")]
    [InlineData("foo.cn/bar", "http://foo.cn/bar")]
    [InlineData("no link here", null)]
    [InlineData("版本 1.2.3", null)]
    [InlineData("abc.txt", null)]
    [InlineData("a.b", null)]
    public void UrlDetectionMatchesMac(string text, string? expected)
    {
        Assert.Equal(expected, UrlDetector.FirstUrl(text));
    }

    /// <summary>以下两例故意与 macOS 不同：NSDataDetector 在这里的结果明显是错的。</summary>
    [Theory]
    [InlineData("访问https://a.com看看", "https://a.com")]          // mac 会把后面的中文算进域名
    [InlineData("(https://x.org/a(b))", "https://x.org/a(b)")]   // mac 会保留未配对的右括号
    public void UrlDetectionImprovesOnMac(string text, string expected)
    {
        Assert.Equal(expected, UrlDetector.FirstUrl(text));
    }

    [Fact]
    public void PreviewCountsUserVisibleCharacters()
    {
        // 239 个汉字 + 1 个家庭 emoji（8 个 UTF-16 单元）+ 1 个汉字：截到第 240 个字符，正好包含整个 emoji。
        var text = new string('字', 239) + "👨‍👩‍👧" + "尾";
        var preview = ClipboardRecordFactory.Prefix(text, 240);
        Assert.Equal(247, preview.Length);
        Assert.EndsWith("👨‍👩‍👧", preview);
    }
}
