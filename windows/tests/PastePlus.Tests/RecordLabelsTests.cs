using PastePlus.Core.Models;
using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class RecordLabelsTests
{
    [Theory]
    [InlineData("#FF8644", 0xFF, 0x86, 0x44)]
    [InlineData("  #abc ", 0xAA, 0xBB, 0xCC)]
    [InlineData("0x112233", 0x11, 0x22, 0x33)]
    [InlineData("#11223380", 0x11, 0x22, 0x33)]
    [InlineData("rgb(170, 187, 204)", 170, 187, 204)]
    [InlineData("rgba(10,20,30,0.5)", 10, 20, 30)]
    [InlineData("100%, 0%, 50%", 255, 0, 128)]
    [InlineData("300, -5, 12.6", 255, 0, 13)]
    public void ParsesColorValuesLikeMac(string text, int r, int g, int b)
    {
        Assert.Equal(new ColorValue((byte)r, (byte)g, (byte)b), ColorValue.Parse(text));
    }

    [Theory]
    [InlineData("FF8644")]
    [InlineData("#12345")]
    [InlineData("#GGHHII")]
    [InlineData("rgb(1, 2)")]
    [InlineData("1, 2")]
    [InlineData("hello")]
    [InlineData("")]
    public void RejectsNonColors(string text)
    {
        Assert.Null(ColorValue.Parse(text));
    }

    [Fact]
    public void PicksReadableForeground()
    {
        Assert.True(new ColorValue(0xFF, 0xFF, 0xFF).PrefersDarkForeground);
        Assert.False(new ColorValue(0x12, 0x17, 0x22).PrefersDarkForeground);
    }

    [Fact]
    public void LabelsTextLinkImageAndColorCards()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var text = Record(ClipboardKind.Text, "你好，世界", text: "你好，世界");
        var color = Record(ClipboardKind.Text, "#FF8644", text: "#FF8644");
        var link = Record(ClipboardKind.Link, "https://akang.store/apps/pasteplus/", url: "https://akang.store/apps/pasteplus/");
        var image = Record(ClipboardKind.Image, "图片 3 KB");

        Assert.Equal(("文本", "5 个字符"), (RecordLabels.KindTitle(text), RecordLabels.Size(text)));
        Assert.Equal("颜色", RecordLabels.KindTitle(color));
        Assert.Equal(("链接", "akang.store"), (RecordLabels.KindTitle(link), RecordLabels.LinkHost(link)));
        Assert.Equal(("图片", "图片"), (RecordLabels.KindTitle(image), RecordLabels.Size(image)));
        Assert.Null(RecordLabels.ColorOf(Record(ClipboardKind.Text, "#FF8644" + new string(' ', 80), text: "#FF8644" + new string(' ', 80))));
    }

    [Fact]
    public void ShowsSourceNameWithoutExeSuffix()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal("Notepad", RecordLabels.Source(Record(ClipboardKind.Text, "a") with { SourceName = "Notepad.exe" }));
        Assert.Equal("Microsoft Edge", RecordLabels.Source(Record(ClipboardKind.Text, "a") with { SourceName = "Microsoft Edge" }));
        Assert.Equal("未知来源", RecordLabels.Source(Record(ClipboardKind.Text, "a") with { SourceName = " " }));
    }

    private static ClipboardRecord Record(ClipboardKind kind, string preview, string? text = null, string? url = null) => new()
    {
        Kind = kind,
        Preview = preview,
        Text = text,
        UrlString = url,
        ContentHash = preview,
        CreatedAt = DateTimeOffset.UnixEpoch,
    };
}
