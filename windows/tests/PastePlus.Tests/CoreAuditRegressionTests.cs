using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using Microsoft.Data.Sqlite;
using PastePlus.Core.Models;
using PastePlus.Core.Platform;
using PastePlus.Core.Presentation;
using PastePlus.Core.Records;
using PastePlus.Core.Search;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;
using PastePlus.Updates;

namespace PastePlus.Tests;

public sealed class CoreAuditRegressionTests
{
    [Fact]
    public void StartupSqliteBusyDoesNotWipeWalOrRestoreBackup()
    {
        using var dir = new TestData.TempDirectory();
        var dbPath = dir.File("database.sqlite3");
        var images = new ImageFileStore(dir.File("Images"));
        var clock = new ManualClock(new DateTimeOffset(2026, 11, 20, 8, 0, 0, TimeSpan.Zero));

        using (var initial = HistoryStore.Open(dbPath, images, clock))
        {
            initial.Upsert(
                ClipboardRecordFactory.Create(new ClipboardPayload.Text("from-backup"), ClipboardHistoryLimits.Default, clock.Now),
                ClipboardHistoryLimits.Default);
            initial.Backup();
            clock.Advance(TimeSpan.FromMinutes(1));
            initial.Upsert(
                ClipboardRecordFactory.Create(new ClipboardPayload.Text("live-wal-row"), ClipboardHistoryLimits.Default, clock.Now),
                ClipboardHistoryLimits.Default);
        }

        // Write a second WAL entry via a connection that holds an exclusive lock (simulating another live process).
        using (var blocker = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = dbPath, Pooling = false }.ToString()))
        {
            blocker.Open();
            using var cmd = blocker.CreateCommand();
            cmd.CommandText = "BEGIN EXCLUSIVE; INSERT INTO metadata(key, value) VALUES('lock_test', '1') ON CONFLICT(key) DO UPDATE SET value = excluded.value;";
            cmd.ExecuteNonQuery();

            var ex = Assert.Throws<SqliteException>(() => HistoryStore.Open(dbPath, images, clock));
            Assert.Equal(5, ex.SqliteErrorCode); // SQLITE_BUSY
            Assert.Empty(Directory.GetFiles(dir.Path, "*.corrupt-*"));
        }

        using var reopened = HistoryStore.Open(dbPath, images, clock);
        Assert.Null(reopened.RestoredFromBackup);
        var texts = reopened.Query(new HistoryQuery()).Records.Select(r => r.Text).ToList();
        Assert.Contains("live-wal-row", texts);
    }

    [Fact]
    public void BackupFailureCleansTempFilesAndKeepsCommittedImage()
    {
        using var dir = new TestData.TempDirectory();
        var dbPath = dir.File("database.sqlite3");
        var images = new ImageFileStore(dir.File("Images"));
        var clock = new ManualClock(new DateTimeOffset(2026, 11, 20, 8, 0, 0, TimeSpan.Zero));
        using var store = HistoryStore.Open(dbPath, images, clock);

        // Place a directory at BackupPath so File.Move(temporary, BackupPath, overwrite: true) fails.
        Directory.CreateDirectory(store.BackupPath);

        Assert.ThrowsAny<Exception>(() => store.Backup());
        Assert.Empty(Directory.GetFiles(dir.Path, "*.tmp-*"));

        clock.Advance(TimeSpan.FromDays(2)); // Triggers MaybeBackup inside Upsert
        var png = TestData.Png(20, 20, 42);
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Image(png), ClipboardHistoryLimits.Default, clock.Now);
        store.Upsert(record, ClipboardHistoryLimits.Default, imageBytes: png);

        Assert.True(File.Exists(images.Resolve(record.ImagePath!)));
        Assert.Single(store.Query(new HistoryQuery()).Records);
        Assert.Empty(Directory.GetFiles(dir.Path, "*.tmp-*"));
    }

    [Fact]
    public void UpsertRollsBackImageOnTransactionFailureOnlyWhenNewlyWritten()
    {
        using var dir = new TestData.TempDirectory();
        var dbPath = dir.File("database.sqlite3");
        var images = new ImageFileStore(dir.File("Images"));
        var clock = new ManualClock(new DateTimeOffset(2026, 11, 20, 8, 0, 0, TimeSpan.Zero));
        using var store = HistoryStore.Open(dbPath, images, clock);

        var png = TestData.Png(16, 16, 9);
        var record = ClipboardRecordFactory.Create(new ClipboardPayload.Image(png), ClipboardHistoryLimits.Default, clock.Now);

        // Force a SQLite trigger failure during InsertOrReplace
        using (var raw = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = dbPath, Pooling = false }.ToString()))
        {
            raw.Open();
            using var cmd = raw.CreateCommand();
            cmd.CommandText = "CREATE TRIGGER fail_insert BEFORE INSERT ON clipboard_records BEGIN SELECT RAISE(ABORT, 'boom'); END;";
            cmd.ExecuteNonQuery();
        }

        Assert.Throws<SqliteException>(() => store.Upsert(record, ClipboardHistoryLimits.Default, imageBytes: png));
        Assert.False(File.Exists(images.Resolve(record.ImagePath!)));
    }

    [Fact]
    public void UrlDetectorRunsLinearlyOnAdversarialInputs()
    {
        var adversarialUnderscores = string.Concat(Enumerable.Repeat("a_", 125_000));
        var adversarialDots = string.Concat(Enumerable.Repeat("a.", 125_000));

        var sw = Stopwatch.StartNew();
        Assert.Null(UrlDetector.FirstUrl(adversarialUnderscores));
        Assert.Null(UrlDetector.FirstUrl(adversarialDots));
        sw.Stop();

        Assert.True(sw.Elapsed < TimeSpan.FromSeconds(1), $"UrlDetector took {sw.ElapsedMilliseconds} ms");
        Assert.Equal("https://example.com/a", UrlDetector.FirstUrl("see https://example.com/a."));
        Assert.Equal("mailto:me@example.com", UrlDetector.FirstUrl("mail me@example.com."));
    }

    [Fact]
    public void SearchTextNormalizeSanitizesUnpairedSurrogates()
    {
        Assert.Equal("\uFFFDabc", SearchText.Normalize("\uD800abc"));
        Assert.Equal("abc\uFFFD", SearchText.Normalize("abc\uDC00"));
        Assert.Equal("a\uD83D\uDE00\uFFFDb", SearchText.Normalize("a😀\uD800b"));
    }

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData(".")]
    [InlineData("..")]
    [InlineData("a/b.png")]
    [InlineData("a\\b.png")]
    [InlineData(" a.png")]
    [InlineData("a b.png")]
    public void SaveQrRejectsInvalidImagePathsAndSupportsUpsert(string badPath)
    {
        using var dir = new TestData.TempDirectory();
        using var store = HistoryStore.Open(dir.File("database.sqlite3"), new ImageFileStore(dir.File("Images")));
        var qr = new QrRecord(Guid.NewGuid(), "https://example.com", badPath, null, DateTimeOffset.UtcNow);

        Assert.Throws<ArgumentException>(() => store.SaveQr(qr));

        var valid = qr with { ImagePath = "valid.png" };
        store.SaveQr(valid);
        store.SaveQr(valid with { Content = "https://updated.example.com" });
        var saved = Assert.Single(store.QrCodes());
        Assert.Equal("https://updated.example.com", saved.Content);
    }

    [Fact]
    public async Task PackageDownloaderAbortsOnOverSizeAndRecoversFromHttp416()
    {
        using var dir = new TestData.TempDirectory();
        var url = new Uri("https://example.com/updates/PastePlus-1.0.0-full.nupkg");

        // 1. Over-size with explicit expectedSize aborts on first attempt
        var oversizedHandler = new ScriptedHandler((_, _) =>
        {
            var content = new ByteArrayContent(new byte[2000]);
            content.Headers.ContentLength = 2000;
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = content };
        });
        using (var dl = new PackageDownloader(oversizedHandler, TimeSpan.FromSeconds(5), maxAttempts: 3, TimeSpan.Zero))
        {
            await Assert.ThrowsAsync<IOException>(() => dl.DownloadAsync(url, dir.File("over.nupkg"), 1000, _ => { }));
            Assert.Equal(1, oversizedHandler.Calls);
        }

        // 2. Over-size with null expectedSize & chunked response hits 512 MB cap and aborts
        var giantHandler = new ScriptedHandler((_, _) =>
            new HttpResponseMessage(HttpStatusCode.OK) { Content = new StreamContent(new InfiniteZeroStream()) });
        using (var dl = new PackageDownloader(giantHandler, TimeSpan.FromSeconds(5), maxAttempts: 3, TimeSpan.Zero))
        {
            await Assert.ThrowsAsync<IOException>(() => dl.DownloadAsync(url, dir.File("giant.nupkg"), null, _ => { }));
            Assert.Equal(1, giantHandler.Calls);
        }

        // 3. HTTP 416 on resume resets received=0, truncates file, and retries from start
        var payload = Enumerable.Range(0, 100_000).Select(i => (byte)(i * 3)).ToArray();
        var range416Handler = new ScriptedHandler((req, call) =>
        {
            if (call == 1)
            {
                var content = new StreamContent(new BreakingMemoryStream(payload, 40_000));
                content.Headers.ContentLength = payload.Length;
                return new HttpResponseMessage(HttpStatusCode.OK) { Content = content };
            }
            if (call == 2)
            {
                Assert.Equal(40_000, req.Headers.Range?.Ranges.Single().From);
                return new HttpResponseMessage(HttpStatusCode.RequestedRangeNotSatisfiable);
            }
            Assert.Null(req.Headers.Range);
            var full = new ByteArrayContent(payload);
            full.Headers.ContentLength = payload.Length;
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = full };
        });
        using (var dl = new PackageDownloader(range416Handler, TimeSpan.FromSeconds(5), maxAttempts: 4, TimeSpan.Zero))
        {
            var path = dir.File("416.nupkg");
            await dl.DownloadAsync(url, path, payload.Length, _ => { });
            Assert.Equal(payload, await File.ReadAllBytesAsync(path));
            Assert.Equal(3, range416Handler.Calls);
        }
    }

    [Theory]
    [InlineData("rgb(NaN, 0, 0)")]
    [InlineData("rgb(Infinity, 0, 0)")]
    [InlineData("rgb(-Infinity, 0, 0)")]
    [InlineData("NaN, 0, 0")]
    [InlineData("Infinity%, 0%, 0%")]
    [InlineData("-Infinity%, 0%, 0%")]
    public void ColorValueParseRejectsNonFiniteNumbers(string text)
    {
        Assert.Null(ColorValue.Parse(text));
    }

    [Fact]
    public void FolderLocationsSkipsSymlinksAndHandlesUnreadableFolders()
    {
        using var dir = new TestData.TempDirectory();
        var source = Path.Combine(dir.Path, "source");
        var target = Path.Combine(dir.Path, "target");
        var outside = Path.Combine(dir.Path, "outside");
        Directory.CreateDirectory(source);
        Directory.CreateDirectory(outside);
        File.WriteAllText(Path.Combine(source, "real.txt"), "hello");
        File.WriteAllText(Path.Combine(outside, "secret.txt"), "do-not-copy");

        File.CreateSymbolicLink(Path.Combine(source, "link.txt"), Path.Combine(outside, "secret.txt"));
        Directory.CreateSymbolicLink(Path.Combine(source, "linkdir"), outside);

        FolderLocations.MoveContents(source, target);

        Assert.True(File.Exists(Path.Combine(target, "real.txt")));
        Assert.False(File.Exists(Path.Combine(target, "link.txt")));
        Assert.False(Directory.Exists(Path.Combine(target, "linkdir")));

        if (!OperatingSystem.IsWindows())
        {
            var unreadable = Path.Combine(dir.Path, "locked");
            Directory.CreateDirectory(unreadable);
            File.SetUnixFileMode(unreadable, UnixFileMode.None);
            try
            {
                Assert.False(FolderLocations.IsMissingOrEmpty(unreadable));
                Assert.NotNull(FolderLocations.ProgramProblem(unreadable, target));
                Assert.NotNull(FolderLocations.DataProblem(unreadable));
                Assert.NotNull(FolderLocations.MoveProblem(target, unreadable));
                var resolved = FolderLocations.Resolve(unreadable, FolderLocations.ProgramFolderName);
                Assert.Equal(Path.Combine(unreadable, FolderLocations.ProgramFolderName), resolved);
            }
            finally
            {
                File.SetUnixFileMode(unreadable, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            }
        }
    }

    [Fact]
    public void GroupsWindowFunctionAndFuzzyChunkingWorkCorrectly()
    {
        using var dir = new TestData.TempDirectory();
        var images = new ImageFileStore(dir.File("Images"));
        var clock = new ManualClock(new DateTimeOffset(2026, 11, 20, 8, 0, 0, TimeSpan.Zero));
        using var store = HistoryStore.Open(dir.File("database.sqlite3"), images, clock);

        var ids = new List<Guid>();
        for (var i = 0; i < 600; i++)
        {
            var rec = ClipboardRecordFactory.Create(new ClipboardPayload.Text($"needle-{i}"), ClipboardHistoryLimits.Default, clock.Now);
            store.Upsert(rec, ClipboardHistoryLimits.Default);
            ids.Add(rec.Id);
            clock.Advance(TimeSpan.FromMilliseconds(10));
        }

        // Fuzzy query > 500 matches exercises IN (...) chunking, and clamped Offset/Limit do not fail
        var page = store.Query(new HistoryQuery(Text: "needle", Offset: -5, Limit: 600));
        Assert.Equal(600, page.TotalCount);
        Assert.Equal(600, page.Records.Count);

        var group = new ClipboardGroup { Name = "TestGroup", ColorIndex = 2, CreatedAt = clock.Now, UpdatedAt = clock.Now };
        store.CreateGroup(group, ids.Take(6).ToList());
        Assert.True(store.GroupExists(group.Id));
        var summary = Assert.Single(store.FetchGroups());
        Assert.Equal(6, summary.MemberCount);
        Assert.Equal(ClipboardGroupSummary.PreviewLimit, summary.PreviewRecords.Count);
        Assert.Equal(ids.Take(ClipboardGroupSummary.PreviewLimit), summary.PreviewRecords.Select(r => r.Id));
    }

    [Fact]
    public void SettingsCodecHandlesCorruptJsonAndNonFiniteDoubles()
    {
        var parsed = SettingsCodec.Parse(Encoding.UTF8.GetBytes("{not valid json"));
        Assert.Empty(parsed);

        var settings = new AppSettings
        {
            ScreenshotRectangleCornerRadius = double.NaN,
            ScreenshotOutputRadius = double.PositiveInfinity,
            ScreenshotStrokeSize = double.NegativeInfinity,
            ScreenshotTextSize = double.NaN,
        };
        var encoded = SettingsCodec.Encode(settings);
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse(encoded));
        Assert.Equal(0, decoded.ScreenshotRectangleCornerRadius);
        Assert.Equal(0, decoded.ScreenshotOutputRadius);
        Assert.Equal(4.8, decoded.ScreenshotStrokeSize);
        Assert.Equal(18, decoded.ScreenshotTextSize);
    }

    [Fact]
    public async Task HistoryServiceGuardsDuplicateStartAndTimesOutStalledClipboardOnDispose()
    {
        using var dir = new TestData.TempDirectory();
        var images = new ImageFileStore(dir.File("Images"));
        using var store = HistoryStore.Open(dir.File("database.sqlite3"), images);
        var settings = new SettingsService(store);
        var clipboard = new StallingClipboard();
        var service = new HistoryService(store, images, settings, clipboard, new NullForeground(), new NullPasteTarget());

        service.Start();
        service.Start();
        Assert.Equal(1, clipboard.SubscriberCount);

        clipboard.Trigger();
        await clipboard.ReadStarted.Task.WaitAsync(TimeSpan.FromSeconds(2));

        var sw = Stopwatch.StartNew();
        await service.DisposeAsync();
        sw.Stop();
        Assert.True(sw.Elapsed < TimeSpan.FromSeconds(4), $"DisposeAsync hung for {sw.Elapsed}");
        clipboard.Release.TrySetResult();
    }

    private sealed class ScriptedHandler(Func<HttpRequestMessage, int, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public int Calls { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            return Task.FromResult(respond(request, Calls));
        }
    }

    private sealed class BreakingMemoryStream(byte[] data, int breakAfter) : MemoryStream(data, 0, breakAfter)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            var read = await base.ReadAsync(buffer, cancellationToken);
            return read > 0 ? read : throw new IOException("connection reset");
        }
    }

    private sealed class InfiniteZeroStream : Stream
    {
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => 0; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => count;
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => ValueTask.FromResult(buffer.Length);
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private sealed class StallingClipboard : IClipboard
    {
        public int SubscriberCount { get; private set; }
        public TaskCompletionSource ReadStarted { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private EventHandler? _changed;

        public event EventHandler? Changed
        {
            add { _changed += value; SubscriberCount++; }
            remove { _changed -= value; }
        }

        public void Trigger() => _changed?.Invoke(this, EventArgs.Empty);

        public async Task<ClipboardPayload?> ReadAsync(ClipboardHistoryLimits limits)
        {
            ReadStarted.TrySetResult();
            await Release.Task;
            return null;
        }

        public void WriteText(string text) { }
        public Task WriteImageAsync(byte[] png) => Task.CompletedTask;
    }

    private sealed class NullForeground : IForegroundApp
    {
        public SourceApp? Current() => null;
    }

    private sealed class NullPasteTarget : IPasteTarget
    {
        public WindowHandle CaptureForeground() => default;
        public Task<PasteOutcome> PasteIntoAsync(WindowHandle target) => Task.FromResult(PasteOutcome.CopiedOnly);
    }
}
