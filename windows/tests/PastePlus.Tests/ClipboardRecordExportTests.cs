using PastePlus.Core.Records;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

public class ClipboardRecordExportTests
{
    [Fact]
    public void ExportsOriginalTextAndImageWithoutOverwriting()
    {
        using var directory = new TestData.TempDirectory();
        var text = ClipboardRecordFactory.Create(new ClipboardPayload.Text("原始内容\nsecond line"), ClipboardHistoryLimits.Default, DateTimeOffset.UtcNow);
        var first = ClipboardRecordExport.Save(text, null, directory.Path);
        File.WriteAllText(first, "existing");
        var second = ClipboardRecordExport.Save(text, null, directory.Path);
        Assert.NotEqual(first, second);
        Assert.Equal("existing", File.ReadAllText(first));
        Assert.Equal(text.Text, File.ReadAllText(second));

        var png = TestData.Png(320, 200);
        var source = directory.File("source.png");
        File.WriteAllBytes(source, png);
        var image = ClipboardRecordFactory.Create(new ClipboardPayload.Image(png), ClipboardHistoryLimits.Default, DateTimeOffset.UtcNow);
        var exported = ClipboardRecordExport.Save(image, source, directory.Path);
        Assert.Equal(png, File.ReadAllBytes(exported));
        Assert.Throws<FileNotFoundException>(() => ClipboardRecordExport.Save(image, directory.File("missing.png"), directory.Path));
        Assert.Empty(Directory.GetFiles(directory.Path, "*.tmp"));
    }
}
