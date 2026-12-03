using PastePlus.Core.Records;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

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

    [Fact]
    public void SavePngWritesAtomicallyWithoutOverwriting()
    {
        using var directory = new TestData.TempDirectory();
        var png = TestData.Png(64, 48);
        var fixedNow = new DateTimeOffset(2026, 12, 3, 10, 20, 30, TimeSpan.Zero);

        var first = ClipboardRecordExport.SavePng(png, directory.Path, fixedNow);
        var second = ClipboardRecordExport.SavePng(png, directory.Path, fixedNow);

        Assert.NotEqual(first, second);
        Assert.EndsWith(".png", first, StringComparison.OrdinalIgnoreCase);
        Assert.EndsWith("-1.png", second, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(png, File.ReadAllBytes(first));
        Assert.Equal(png, File.ReadAllBytes(second));
        Assert.Empty(Directory.GetFiles(directory.Path, "*.tmp"));
    }

    [Fact]
    public void ExportDirectoryResolvesCreatesAndFallsBackGracefully()
    {
        using var root = new TestData.TempDirectory();
        var fallback = Path.Combine(root.Path, "Downloads");

        // 空路径回落默认下载目录并自动创建
        var fromEmpty = ExportDirectory.Resolve("", fallback);
        Assert.True(FolderLocations.SamePath(fallback, fromEmpty));
        Assert.True(Directory.Exists(fallback));

        // 有效自定义目录不存在时自动创建
        var custom = Path.Combine(root.Path, "Custom", "Exports");
        var resolvedCustom = ExportDirectory.Resolve(custom, fallback);
        Assert.True(FolderLocations.SamePath(custom, resolvedCustom));
        Assert.True(Directory.Exists(custom));

        // 相对路径、含空字符、或被普通文件占用时回落默认目录
        Assert.True(FolderLocations.SamePath(fallback, ExportDirectory.Resolve("relative/exports", fallback)));
        Assert.True(FolderLocations.SamePath(fallback, ExportDirectory.Resolve("bad\0path", fallback)));

        var filePath = Path.Combine(root.Path, "not-a-folder");
        File.WriteAllText(filePath, "occupied");
        Assert.True(FolderLocations.SamePath(fallback, ExportDirectory.Resolve(filePath, fallback)));

        if (!OperatingSystem.IsWindows())
        {
            var readOnlyDir = Path.Combine(root.Path, "ReadOnly");
            Directory.CreateDirectory(readOnlyDir);
            File.SetUnixFileMode(readOnlyDir, UnixFileMode.UserRead | UnixFileMode.UserExecute);
            try
            {
                Assert.True(FolderLocations.SamePath(fallback, ExportDirectory.Resolve(readOnlyDir, fallback)));
            }
            finally
            {
                File.SetUnixFileMode(readOnlyDir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            }
        }
    }
}
