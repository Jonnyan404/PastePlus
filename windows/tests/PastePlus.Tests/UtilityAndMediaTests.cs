using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Tests;

public class UtilityAndMediaTests
{
    [Fact]
    public void UtilityRecordsPersistAndUseExistingDatabaseSchema()
    {
        using var directory = new TestData.TempDirectory();
        using var store = HistoryStore.Open(directory.File("database.sqlite3"), new ImageFileStore(directory.File("Images")));
        var todo = new TodoRecord { Title = "  测试待办  ", Detail = "详情", Priority = "high", Due = DateTimeOffset.Now, SourceId = Guid.NewGuid() };
        store.SaveTodo(todo); var saved = Assert.Single(store.Todos()); Assert.Equal("测试待办", saved.Title); Assert.Equal("最近待办", saved.Category); Assert.Equal(todo.SourceId, saved.SourceId);
        store.SaveTodo(saved with { Completed = true }); Assert.True(Assert.Single(store.Todos()).Completed);
        var qr = new QrRecord(Guid.NewGuid(), "https://example.com", "test.png", todo.SourceId, DateTimeOffset.UtcNow); store.SaveQr(qr);
        Assert.Equal(qr.Content, Assert.Single(store.QrCodes()).Content);
        Assert.Throws<ArgumentException>(() => store.SaveQr(qr with { ImagePath = "../outside.png" }));
        store.DeleteUtility(qr.Id, true); store.DeleteUtility(todo.Id, false); Assert.Empty(store.Todos()); Assert.Empty(store.QrCodes());
    }

    [Fact]
    public void MediaPreferencesRoundTripAndUnknownNestedKeysSurvive()
    {
        var root = SettingsCodec.Parse("""{"screenRecordSettings":{"future":42},"screenshotStyle":{"future":43}}"""u8.ToArray());
        var settings = new AppSettings { Recording = new() { Duration = 12, Fps = 30, AutoZoom = true, Gif = true, Directory = "test", Microphone = true, SystemAudio = true }, CollageGap = 12, CollageAspect = 4, ScreenshotShadow = true, ScreenshotOutputRadius = 14.5, AutoCheckUpdates = false, AutoInstallUpdates = false, TodoPanelOnLeft = true,
            CollageFavorites = "1:2", CollageBackgroundImage = "background.png", CollageBorderColor = 0xFF123456, ScreenshotSizesByDisplay = "{\"screen\":{\"stroke\":8}}" };
        var saved = SettingsCodec.Parse(SettingsCodec.Encode(settings, root)); Assert.Equal(settings, SettingsCodec.Decode(saved));
        Assert.Equal(42, saved["screenRecordSettings"]!["future"]!.GetValue<int>());
        Assert.True(saved["screenRecordSettings"]!["recordSystemAudio"]!.GetValue<bool>()); // 与 mac 同名
        Assert.Equal(43, saved["screenshotStyle"]!["future"]!.GetValue<int>());
        foreach (var aspect in CollageLayout.Aspects)
        for (var layout = 0; layout < CollageLayout.Titles.Length; layout++) Assert.Equal(1, CollageLayout.Slots(layout, aspect.Width >= aspect.Height).Sum(slot => slot.Width * slot.Height), 6);
    }

    [Fact]
    public void FileRecordsKeepPathsAndSourceSearchFollowsContentMatches()
    {
        using var directory = new TestData.TempDirectory();
        var path = directory.File("test.txt"); File.WriteAllText(path, "do not read this into history");
        var file = ClipboardRecordFactory.Create(new ClipboardPayload.Files([path]), new(), DateTimeOffset.UtcNow);
        Assert.Equal(ClipboardKind.File, file.Kind); Assert.Equal(new[] { path }, file.FilePaths); Assert.DoesNotContain("do not read", file.Text);
        using var store = HistoryStore.Open(directory.File("database.sqlite3"), new ImageFileStore(directory.File("Images")));
        store.Upsert(file with { SourceName = "Editor" }, new());
        var text = ClipboardRecordFactory.Create(new ClipboardPayload.Text("Editor"), new(), DateTimeOffset.UtcNow.AddMinutes(-1)); store.Upsert(text, new());
        var page = store.Query(new("editor")); Assert.Equal(text.Id, page.Records[0].Id); Assert.Equal(file.Id, page.Records[1].Id);
        Assert.Equal(file.Id, Assert.Single(store.Query(new(Filter: HistoryFilter.File)).Records).Id);
        var exported = ClipboardRecordExport.Save(file, null, directory.File("Downloads")); Assert.Equal("do not read this into history", File.ReadAllText(Path.Combine(exported, "test.txt")));
        Assert.NotEqual(exported, ClipboardRecordExport.Save(file, null, directory.File("Downloads")));
    }

    [Fact]
    public void SelectionRebasePreservesAbsoluteAnnotationPositionsAndNumberingCanStayStable()
    {
        var document = new CaptureDocument();
        var first = new CaptureAnnotation(CaptureTool.Rectangle, new(0.2, 0.2), new(0.8, 0.8), 0xFF0000, 3, SequenceNumber: 1);
        var second = first with { Id = Guid.NewGuid(), SequenceNumber = 2 }; document.Add(first); document.Add(second);
        document.Delete(first.Id, renumber: false); Assert.Equal(2, Assert.Single(document.Annotations).SequenceNumber);
        document.Rebase(new(10, 20, 100, 100), new(0, 0, 200, 200));
        var rebased = Assert.Single(document.Annotations); Assert.Equal(0.15, rebased.Start.X, 6); Assert.Equal(0.2, rebased.Start.Y, 6);
        Assert.True(document.CanUndo);
    }
}
