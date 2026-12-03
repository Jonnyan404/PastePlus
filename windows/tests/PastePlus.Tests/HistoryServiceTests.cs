using PastePlus.Core.Models;
using PastePlus.Core.Platform;
using PastePlus.Core.Records;
using PastePlus.Core.Services;
using PastePlus.Core.Storage;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

public sealed class HistoryServiceTests : IAsyncDisposable
{
    private readonly TestData.TempDirectory _dir = new();
    private readonly ManualClock _clock = new(new DateTimeOffset(2026, 11, 2, 8, 0, 0, TimeSpan.Zero));
    private readonly FakeClipboard _clipboard = new();
    private readonly FakePasteTarget _paste = new();
    private readonly HistoryStore _store;
    private readonly SettingsService _settings;
    private readonly HistoryService _service;

    public HistoryServiceTests()
    {
        var images = new ImageFileStore(_dir.File("Images"));
        _store = HistoryStore.Open(_dir.File("database.sqlite3"), images, _clock);
        _settings = new SettingsService(_store);
        _service = new HistoryService(_store, images, _settings, _clipboard, new FakeForeground(), _paste, _clock);
    }

    public async ValueTask DisposeAsync()
    {
        await _service.DisposeAsync();
        _store.Dispose();
        _dir.Dispose();
    }

    [Fact]
    public async Task IngestsTextWithSource()
    {
        _clipboard.Next = new ClipboardPayload.Text("hello");

        await _service.IngestCurrentAsync(new SourceApp("记事本", @"C:\Windows\notepad.exe"));

        var record = Assert.Single(_service.Query(new HistoryQuery()).Records);
        Assert.Equal("hello", record.Text);
        Assert.Equal("记事本", record.SourceName);
    }

    [Fact]
    public async Task IngestsImageToFile()
    {
        _clipboard.Next = new ClipboardPayload.Image(TestData.Png(20, 20));

        await _service.IngestCurrentAsync(null);

        var record = Assert.Single(_service.Query(new HistoryQuery()).Records);
        Assert.True(File.Exists(_service.ImageFilePath(record)));
    }

    [Fact]
    public async Task ScreenshotCopyStoresImageOnceAndNotifiesHistory()
    {
        var png = TestData.Png(120, 80);
        _clipboard.Next = new ClipboardPayload.Text("unrelated clipboard content");
        var changes = 0;
        _service.Changed += (_, _) => changes++;

        await _service.CopyImageAsync(png);
        await _service.IngestCurrentAsync(new SourceApp("记事本", @"C:\Windows\notepad.exe"));

        var record = Assert.Single(_service.Query(new HistoryQuery(Filter: HistoryFilter.Image)).Records);
        Assert.Equal(png, _clipboard.LastWrittenImage);
        Assert.Equal(png, await File.ReadAllBytesAsync(_service.ImageFilePath(record)!));
        Assert.Equal("PastePlus", record.SourceName);
        Assert.Equal(Environment.ProcessPath, record.SourceBundle);
        Assert.Equal(1, _service.Query(new HistoryQuery()).TotalCount);
        Assert.Equal(1, changes);
        Assert.Equal(1, _service.Version);
    }

    [Fact]
    public async Task RepeatedScreenshotCopyMovesFavoriteToTopWithoutDuplicating()
    {
        var png = TestData.Png(120, 80);
        await _service.CopyImageAsync(png);
        var original = Assert.Single(_service.Query(new HistoryQuery()).Records);
        _service.ToggleFavorite(original);
        _clock.Advance(TimeSpan.FromMinutes(1));
        _clipboard.Next = new ClipboardPayload.Text("newer record");
        await _service.IngestCurrentAsync(null);
        _clock.Advance(TimeSpan.FromMinutes(1));

        await _service.CopyImageAsync(png);

        var records = _service.Query(new HistoryQuery()).Records;
        Assert.Equal(2, records.Count);
        Assert.Equal(original.Id, records[0].Id);
        Assert.True(records[0].IsFavorite);
        Assert.Equal(_clock.Now, records[0].CreatedAt);
    }

    [Fact]
    public async Task ExplicitScreenshotCopyStillRecordsWhenMonitoringIsPausedLikeMac()
    {
        _settings.Update(settings => settings with { IsMonitoringPaused = true });
        var png = TestData.Png(120, 80);

        await _service.CopyImageAsync(png);

        Assert.Equal(png, _clipboard.LastWrittenImage);
        Assert.Single(_service.Query(new HistoryQuery()).Records);
    }

    [Fact]
    public async Task ScreenshotCopyFailureDoesNotCreateHistory()
    {
        _clipboard.WriteImageError = new IOException("clipboard is busy");
        var changes = 0;
        _service.Changed += (_, _) => changes++;

        await Assert.ThrowsAsync<IOException>(() => _service.CopyImageAsync(TestData.Png(120, 80)));

        Assert.Empty(_service.Query(new HistoryQuery()).Records);
        Assert.False(Directory.Exists(_dir.File("Images")));
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task CopyingExistingImageDoesNotIngestAgain()
    {
        _clipboard.Next = new ClipboardPayload.Image(TestData.Png(120, 80));
        await _service.IngestCurrentAsync(new SourceApp("画图", @"C:\Windows\mspaint.exe"));
        var original = Assert.Single(_service.Query(new HistoryQuery()).Records);
        var version = _service.Version;
        _clock.Advance(TimeSpan.FromMinutes(1));

        await _service.CopyAsync(original);
        await _service.IngestCurrentAsync(null);

        Assert.Equal(original, Assert.Single(_service.Query(new HistoryQuery()).Records));
        Assert.Equal(version, _service.Version);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task ScreenshotOverHistoryLimitIsCopiedWithoutCreatingHistory(bool exceedBytes)
    {
        _settings.Update(settings => settings with
        {
            HistoryLimits = settings.HistoryLimits with { MaximumImageBytes = 1024 * 1024, MaximumImagePixels = 1_000_000 },
        });
        var png = TestData.Png(exceedBytes ? 120 : 2000, exceedBytes ? 80 : 1000);
        if (exceedBytes) Array.Resize(ref png, 1024 * 1024 + 1);
        var changes = 0;
        _service.Changed += (_, _) => changes++;

        await _service.CopyImageAsync(png);

        Assert.Equal(png, _clipboard.LastWrittenImage);
        Assert.Empty(_service.Query(new HistoryQuery()).Records);
        Assert.False(Directory.Exists(_dir.File("Images")));
        Assert.Equal(0, changes);
    }

    [Fact]
    public async Task IngestImageDirectlyEntersHistoryWithoutOverwritingClipboardAndDeduplicates()
    {
        var png = TestData.Png(160, 90);
        _clipboard.Next = new ClipboardPayload.Text("user clipboard content");
        _settings.Update(settings => settings with { IsMonitoringPaused = true });
        var group = _service.CreateGroup("截图收集", 2, [], startCollecting: true);

        var created = await _service.IngestImageAsync(png);
        Assert.NotNull(created);
        Assert.Null(_clipboard.LastWrittenImage);
        Assert.Null(_clipboard.LastWrittenText);
        Assert.Equal("PastePlus", created!.SourceName);
        Assert.Equal(Environment.ProcessPath, created.SourceBundle);
        Assert.True(created.IsFavorite);
        Assert.Equal(created, _service.FindRecord(created.Id));
        Assert.Contains(created.Id, _service.GroupMembers(group.Id).Select(r => r.Id));

        // 相同图片再次钉图：复用已有记录 ID 并保留收藏状态与收藏夹成员关系。
        _clock.Advance(TimeSpan.FromMinutes(3));
        var deduped = await _service.IngestImageAsync(png);
        Assert.NotNull(deduped);
        Assert.Equal(created.Id, deduped!.Id);
        Assert.True(deduped.IsFavorite);
        Assert.Equal(1, _service.Query(new HistoryQuery()).TotalCount);

        _service.Delete(deduped);
        Assert.Null(_service.FindRecord(created.Id));
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public async Task IngestImageOverHistoryLimitReturnsNullWithoutThrowing(bool exceedBytes)
    {
        _settings.Update(settings => settings with
        {
            HistoryLimits = settings.HistoryLimits with { MaximumImageBytes = 1024 * 1024, MaximumImagePixels = 1_000_000 },
        });
        var png = TestData.Png(exceedBytes ? 120 : 2000, exceedBytes ? 80 : 1000);
        if (exceedBytes) Array.Resize(ref png, 1024 * 1024 + 1);

        var result = await _service.IngestImageAsync(png);
        Assert.Null(result);
        Assert.Null(_clipboard.LastWrittenImage);
        Assert.Empty(_service.Query(new HistoryQuery()).Records);
    }

    [Fact]
    public async Task CopiedTextIsStoredOnceWithPastePlusSource()
    {
        _clipboard.Next = new ClipboardPayload.Text("unrelated clipboard content");
        var changes = 0;
        _service.Changed += (_, _) => changes++;

        await _service.CopyTextAsync("识别出的文字");
        await _service.IngestCurrentAsync(new SourceApp("记事本", @"C:\Windows\notepad.exe"));

        var record = Assert.Single(_service.Query(new HistoryQuery()).Records);
        Assert.Equal("识别出的文字", record.Text);
        Assert.Equal("识别出的文字", _clipboard.LastWrittenText);
        Assert.Equal("PastePlus", record.SourceName);
        Assert.Equal(Environment.ProcessPath, record.SourceBundle);
        Assert.Equal(1, changes);
    }

    [Fact]
    public async Task CopiedTextIsRecordedWhileMonitoringIsPausedAndEmptyTextIsIgnored()
    {
        _settings.Update(settings => settings with { IsMonitoringPaused = true });

        await _service.CopyTextAsync("#3366FF");
        await _service.CopyTextAsync("");

        var record = Assert.Single(_service.Query(new HistoryQuery()).Records);
        Assert.Equal("#3366FF", record.Text);
        Assert.Equal("#3366FF", _clipboard.LastWrittenText);
    }

    [Fact]
    public async Task PausedMonitoringSkipsIngest()
    {
        _settings.Update(s => s with { IsMonitoringPaused = true });
        _clipboard.Next = new ClipboardPayload.Text("secret");

        await _service.IngestCurrentAsync(null);

        Assert.Equal(0, _service.Query(new HistoryQuery()).TotalCount);
    }

    [Fact]
    public async Task PasteWritesClipboardAndMovesRecordToTop()
    {
        _clipboard.Next = new ClipboardPayload.Text("first");
        await _service.IngestCurrentAsync(null);
        _clock.Advance(TimeSpan.FromMinutes(1));
        _clipboard.Next = new ClipboardPayload.Text("second");
        await _service.IngestCurrentAsync(null);
        var first = _service.Query(new HistoryQuery()).Records.Single(r => r.Text == "first");
        _clock.Advance(TimeSpan.FromMinutes(1));

        var outcome = await _service.PasteAsync(first, new WindowHandle(42));

        Assert.Equal(PasteOutcome.Pasted, outcome);
        Assert.Equal("first", _clipboard.LastWrittenText);
        Assert.Equal(new WindowHandle(42), _paste.LastTarget);
        Assert.Equal("first", _service.Query(new HistoryQuery()).Records[0].Text);
    }

    [Fact]
    public async Task ClipboardEventsAreDebouncedAndIngested()
    {
        var clock = TimeProvider.System; // 这里需要真实计时器驱动防抖
        await using var service = new HistoryService(_store, new ImageFileStore(_dir.File("Images")), _settings, _clipboard, new FakeForeground(), _paste, clock);
        var changed = new TaskCompletionSource();
        service.Changed += (_, _) => changed.TrySetResult();
        service.Start();

        _clipboard.Next = new ClipboardPayload.Text("from event");
        _clipboard.RaiseChanged();
        _clipboard.RaiseChanged();

        await changed.Task.WaitAsync(TimeSpan.FromSeconds(5));
        Assert.Equal(1, _clipboard.ReadCount);
        Assert.Equal("from event", _service.Query(new HistoryQuery()).Records[0].Text);
    }

    [Fact]
    public async Task FavoritesSurviveBudgetsAndQuickActionsQueryCompleteHistory()
    {
        for (var index = 0; index < 8; index++)
        {
            _clipboard.Next = new ClipboardPayload.Text($"text-{index}");
            await _service.IngestCurrentAsync(null);
            _clock.Advance(TimeSpan.FromMinutes(1));
        }
        var oldest = _service.Query(new HistoryQuery()).Records[^1];
        _service.ToggleFavorite(oldest);
        var favoriteRule = new QuickActionBinding { Source = QuickActionSource.Favorites };
        var favorite = Assert.Single(_service.Query(favoriteRule.HistoryQuery).Records);
        Assert.Equal(oldest.Id, favorite.Id);
        Assert.True(favorite.IsFavorite);
        var textRule = new QuickActionBinding { Source = QuickActionSource.Text, Position = 5 };
        Assert.Equal("text-3", Assert.Single(_service.Query(textRule.HistoryQuery).Records).Text);

        _settings.Update(settings => settings with { HistoryLimits = settings.HistoryLimits with { MaximumRecordCount = 1 } });
        Assert.Equal(2, _service.Query(new HistoryQuery()).TotalCount);
        _service.ToggleFavorite(favorite);
        Assert.Empty(_service.Query(favoriteRule.HistoryQuery).Records);
        Assert.Equal(1, _service.Query(new HistoryQuery()).TotalCount);
    }

    private sealed class FakeClipboard : IClipboard
    {
        public ClipboardPayload? Next { get; set; }
        public string? LastWrittenText { get; private set; }
        public byte[]? LastWrittenImage { get; private set; }
        public Exception? WriteImageError { get; set; }
        public int ReadCount { get; private set; }

        public event EventHandler? Changed;

        public void RaiseChanged() => Changed?.Invoke(this, EventArgs.Empty);

        public Task<ClipboardPayload?> ReadAsync(ClipboardHistoryLimits limits)
        {
            ReadCount++;
            return Task.FromResult(Next);
        }

        public void WriteText(string text)
        {
            LastWrittenText = text;
            // 与真实剪贴板一样：自己写入的内容，监听读取时会跳过。
            Next = null;
        }

        public Task WriteImageAsync(byte[] png)
        {
            if (WriteImageError is not null) return Task.FromException(WriteImageError);
            LastWrittenImage = png;
            Next = null;
            return Task.CompletedTask;
        }
    }

    private sealed class FakePasteTarget : IPasteTarget
    {
        public WindowHandle? LastTarget { get; private set; }

        public WindowHandle CaptureForeground() => new(1);

        public Task<PasteOutcome> PasteIntoAsync(WindowHandle target)
        {
            LastTarget = target;
            return Task.FromResult(PasteOutcome.Pasted);
        }
    }

    private sealed class FakeForeground : IForegroundApp
    {
        public SourceApp? Current() => null;
    }
}
