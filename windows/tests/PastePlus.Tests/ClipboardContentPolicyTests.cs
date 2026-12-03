using PastePlus.Core.Records;

namespace PastePlus.Tests;

public sealed class ClipboardContentPolicyTests
{
    private static readonly string Temp = Path.Combine(Path.GetTempPath(), "pp-cache");
    private static readonly string[] Caches = [Temp];
    private static readonly string Documents = Path.Combine(Path.GetTempPath() + "-other", "Pictures");

    [Fact]
    public void FilesWithBitmapAreRecordedAsImage()
    {
        // 钉钉复制图片：CF_HDROP 指向缓存文件，同时附带位图。
        var files = new[] { Path.Combine(Documents, "a.txt") };
        Assert.Equal(ClipboardContentChoice.Image, ClipboardContentPolicy.Choose(files, hasText: false, hasImage: true, isRichText: false, Caches));
    }

    [Fact]
    public void ExplorerFilesStayFiles()
    {
        var files = new[] { Path.Combine(Documents, "photo.png"), Path.Combine(Documents, "b.docx") };
        Assert.Equal(ClipboardContentChoice.Files, ClipboardContentPolicy.Choose(files, false, false, false, Caches));
        Assert.Equal(ClipboardContentChoice.Files, ClipboardContentPolicy.Choose([Path.Combine(Documents, "photo.png")], false, false, false, Caches));
    }

    [Fact]
    public void SingleCachedImageFileIsRecordedAsImage()
    {
        Assert.Equal(ClipboardContentChoice.ImageFile, ClipboardContentPolicy.Choose([Path.Combine(Temp, "DingTalk", "x.JPG")], false, false, false, Caches));
        Assert.Equal(ClipboardContentChoice.Files, ClipboardContentPolicy.Choose([Path.Combine(Temp, "x.zip")], false, false, false, Caches));
        Assert.Equal(ClipboardContentChoice.Files, ClipboardContentPolicy.Choose([Path.Combine(Temp, "a.png"), Path.Combine(Temp, "b.png")], false, false, false, Caches));
        // 只是名字以缓存目录开头的兄弟目录不算。
        Assert.Equal(ClipboardContentChoice.Files, ClipboardContentPolicy.Choose([Temp + "2" + Path.DirectorySeparatorChar + "a.png"], false, false, false, Caches));
    }

    [Fact]
    public void TextAndImageRulesMatchMac()
    {
        Assert.Equal(ClipboardContentChoice.Text, ClipboardContentPolicy.Choose(null, true, false, false, Caches));
        Assert.Equal(ClipboardContentChoice.Image, ClipboardContentPolicy.Choose(null, true, true, false, Caches));
        Assert.Equal(ClipboardContentChoice.Text, ClipboardContentPolicy.Choose(null, true, true, true, Caches));
        Assert.Equal(ClipboardContentChoice.None, ClipboardContentPolicy.Choose(null, false, false, false, Caches));
    }
}
