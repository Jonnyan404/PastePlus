using PastePlus.Core.Storage;

namespace PastePlus.Tests;

public sealed class FolderLocationsTests : IDisposable
{
    private readonly string _root = Path.Combine(Path.GetTempPath(), "pp-folders-" + Guid.NewGuid().ToString("N"));

    public FolderLocationsTests() => Directory.CreateDirectory(_root);

    public void Dispose()
    {
        if (Directory.Exists(_root)) Directory.Delete(_root, recursive: true);
    }

    private string Sub(params string[] parts) => Path.Combine([_root, .. parts]);

    [Fact]
    public void ResolveUsesEmptyOrMissingFolderAsIs()
    {
        Assert.Equal(Sub("new"), FolderLocations.Resolve(Sub("new"), FolderLocations.ProgramFolderName));
        Directory.CreateDirectory(Sub("empty"));
        Assert.Equal(Sub("empty"), FolderLocations.Resolve(Sub("empty") + Path.DirectorySeparatorChar, FolderLocations.ProgramFolderName));
    }

    [Fact]
    public void ResolveAddsSubfolderInsideNonEmptyFolder()
    {
        // 选中整个盘或装着别的东西的文件夹时，不能把它交给 Velopack（会被整个替换）。
        File.WriteAllText(Sub("other.txt"), "x");
        Assert.Equal(Sub("PastePlus"), FolderLocations.Resolve(_root, FolderLocations.ProgramFolderName));
        Assert.Equal(Sub("PastePlusData"), FolderLocations.Resolve(_root, FolderLocations.DataFolderName));
    }

    [Fact]
    public void ResolveKeepsFolderAlreadyNamedForPastePlus()
    {
        Directory.CreateDirectory(Sub("PastePlus"));
        File.WriteAllText(Sub("PastePlus", "Update.exe"), "x");
        Assert.Equal(Sub("PastePlus"), FolderLocations.Resolve(Sub("PastePlus"), FolderLocations.ProgramFolderName));
    }

    [Fact]
    public void ProgramProblemRejectsForeignFilesAndNestedData()
    {
        Directory.CreateDirectory(Sub("busy"));
        File.WriteAllText(Sub("busy", "a.txt"), "x");
        Assert.NotNull(FolderLocations.ProgramProblem(Sub("busy"), Sub("data")));
        Assert.NotNull(FolderLocations.ProgramProblem(Sub("app"), Sub("app", "data")));
        Assert.NotNull(FolderLocations.ProgramProblem(Sub("app", "inner"), Sub("app")));
        Assert.Null(FolderLocations.ProgramProblem(Sub("app"), Sub("appdata")));

        Directory.CreateDirectory(Sub("installed"));
        File.WriteAllText(Sub("installed", "Update.exe"), "x");
        Assert.Null(FolderLocations.ProgramProblem(Sub("installed"), Sub("data")));
    }

    [Fact]
    public void DataProblemAcceptsExistingPastePlusData()
    {
        Directory.CreateDirectory(Sub("data"));
        File.WriteAllText(Sub("data", FolderLocations.DatabaseFileName), "x");
        Assert.Null(FolderLocations.DataProblem(Sub("data")));
        File.WriteAllText(Sub("other.txt"), "x");
        Assert.NotNull(FolderLocations.DataProblem(_root));
    }

    [Fact]
    public void MoveContentsCopiesEverythingThenRemovesSource()
    {
        Directory.CreateDirectory(Sub("old", "Images"));
        File.WriteAllText(Sub("old", FolderLocations.DatabaseFileName), "db");
        File.WriteAllBytes(Sub("old", "Images", "a.png"), [1, 2, 3]);

        FolderLocations.MoveContents(Sub("old"), Sub("new", "PastePlusData"));

        Assert.False(Directory.Exists(Sub("old")));
        Assert.Equal("db", File.ReadAllText(Sub("new", "PastePlusData", FolderLocations.DatabaseFileName)));
        Assert.Equal([1, 2, 3], File.ReadAllBytes(Sub("new", "PastePlusData", "Images", "a.png")));
    }

    [Fact]
    public void MoveContentsRefusesUnsafeTargetsAndKeepsSource()
    {
        Directory.CreateDirectory(Sub("old"));
        File.WriteAllText(Sub("old", FolderLocations.DatabaseFileName), "db");
        Directory.CreateDirectory(Sub("busy"));
        File.WriteAllText(Sub("busy", "a.txt"), "x");

        Assert.Throws<IOException>(() => FolderLocations.MoveContents(Sub("old"), Sub("busy")));
        Assert.Throws<IOException>(() => FolderLocations.MoveContents(Sub("old"), Sub("old", "inner")));
        Assert.Throws<IOException>(() => FolderLocations.MoveContents(Sub("old"), Sub("old")));
        Assert.True(File.Exists(Sub("old", FolderLocations.DatabaseFileName)));
        Assert.False(Directory.Exists(Sub("old", "inner")));
    }

    [Fact]
    public void MoveContentsFromMissingSourceJustCreatesTarget()
    {
        FolderLocations.MoveContents(Sub("missing"), Sub("fresh"));
        Assert.True(Directory.Exists(Sub("fresh")));
    }

    [Fact]
    public void CanWriteLeavesNoTraceInNewFolder()
    {
        Assert.True(FolderLocations.CanWrite(Sub("probe", "deep"), out _));
        Assert.False(Directory.Exists(Sub("probe", "deep")));
    }

    [Fact]
    public void ResolveNeverUsesDriveRootDirectly()
    {
        var root = Path.GetPathRoot(_root)!;
        Assert.Equal(Path.Combine(root, "PastePlus"), FolderLocations.Resolve(root, FolderLocations.ProgramFolderName));
    }
}
