using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Nodes;
using PastePlus.Core.Presentation;

namespace PastePlus.App.Services;

public sealed record CaptureSnapshot(string Display, CaptureRegion Region, CaptureAnnotation[] Annotations, string Image);

[JsonSerializable(typeof(List<CaptureSnapshot>))]
[JsonSerializable(typeof(JsonObject))]
internal sealed partial class CaptureMemoryJson : JsonSerializerContext;

/// <summary>最近五次选区与标注按屏幕保存，文件原子替换；关闭记忆立即清除。</summary>
internal static class CaptureMemory
{
    private static readonly object Gate = new();
    private static string Root => Path.Combine(AppPaths.Default.Root, "ScreenshotSnapshots");
    private static string Index => Path.Combine(Root, "index.json");

    public static List<CaptureSnapshot> Load()
    {
        lock (Gate)
        {
            if (!File.Exists(Index)) return [];
            try
            {
                return (JsonSerializer.Deserialize(File.ReadAllText(Index), CaptureMemoryJson.Default.ListCaptureSnapshot) ?? [])
                    .Where(entry => entry is not null && entry.Annotations is not null && entry.Display is not null && entry.Image is not null).Take(5).ToList();
            }
            catch (Exception error) when (error is JsonException or IOException or UnauthorizedAccessException)
            {
                Core.Diagnostics.Log.Error("读取截图记忆失败", error);
                return [];
            }
        }
    }

    public static void Save(CaptureSnapshot snapshot, byte[] png)
    {
        lock (Gate)
        {
            string? temporary = null;
            try
            {
                Directory.CreateDirectory(Root);
                var entries = Load();
                var filename = Guid.NewGuid().ToString("N") + ".png";
                File.WriteAllBytes(Path.Combine(Root, filename), png);
                entries.Insert(0, snapshot with { Image = filename });
                entries = entries.Take(5).ToList();
                temporary = $"{Index}.tmp-{Guid.NewGuid():N}";
                File.WriteAllText(temporary, JsonSerializer.Serialize(entries, CaptureMemoryJson.Default.ListCaptureSnapshot));
                File.Move(temporary, Index, overwrite: true);
                temporary = null;
                var retained = entries.Select(entry => entry.Image).ToHashSet();
                foreach (var path in Directory.EnumerateFiles(Root, "*.png"))
                    if (!retained.Contains(Path.GetFileName(path))) TryDelete(path);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
            {
                Core.Diagnostics.Log.Error("保存截图记忆失败", error);
            }
            finally
            {
                if (temporary is not null) TryDelete(temporary);
            }
        }
    }

    public static void Clear()
    {
        lock (Gate)
        {
            try { if (Directory.Exists(Root)) Directory.Delete(Root, recursive: true); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                Core.Diagnostics.Log.Error("清除截图记忆失败", error);
            }
        }
    }

    private static void TryDelete(string path)
    {
        try { if (File.Exists(path)) File.Delete(path); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
