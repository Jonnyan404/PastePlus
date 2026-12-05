using System.Text.Json;
using System.Text.Json.Nodes;

namespace PastePlus.Core.Settings;

/// <summary>
/// 设置的 JSON 编解码。键名与 mac 版 PersistentSettings 一致。
/// </summary>
/// <remarks>
/// 两条规则保证以后加功能不用做数据迁移：
/// 1. 读取时每个字段缺失或类型不对都回落到默认值；
/// 2. 写回时保留原 JSON 里不认识的键（例如更新版本写入的字段），只覆盖本版本管理的键。
/// 这里手写读写而不用反射序列化，是为了兼容 Native AOT，也让每个字段的默认值一目了然。
/// </remarks>
public static class SettingsCodec
{
    public const int SchemaVersion = 1;

    public static JsonObject Parse(byte[]? payload)
    {
        if (payload is null || payload.Length == 0) return new JsonObject();
        try
        {
            return JsonNode.Parse(payload) as JsonObject ?? new JsonObject();
        }
        catch (JsonException error)
        {
            Diagnostics.Log.Warn($"设置 JSON 解析失败，回落到默认值：{error.Message}");
            return new JsonObject();
        }
    }

    public static AppSettings Decode(JsonObject root)
    {
        var version = ReadInt(root, "schemaVersion") ?? 1;
        if (version > SchemaVersion)
        {
            throw new NotSupportedException(L(
                $"设置版本 {version} 比当前程序支持的版本更新，请升级 PastePlus。",
                $"Settings version {version} is newer than this version of PastePlus supports. Please update PastePlus."));
        }

        var defaults = new AppSettings();
        var limits = DecodeLimits(root["historyLimits"] as JsonObject);
        var screenshot = root["screenshotStyle"] as JsonObject;
        var recording = root["screenRecordSettings"] as JsonObject ?? new JsonObject();
        return new AppSettings
        {
            Recording = new RecordingPreferences
            {
                Duration = Math.Clamp(ReadInt(recording, "durationSeconds") ?? 5, 1, 1800),
                Fps = ReadInt(recording, "framesPerSecond") is 10 or 15 or 24 or 30 or 60 ? ReadInt(recording, "framesPerSecond")!.Value : 15,
                Gif = ReadString(recording, "exportFormat") == "gif", Cursor = ReadBool(recording, "showsCursor") ?? true,
                Clicks = ReadBool(recording, "showClickEffects") ?? true, Keys = ReadBool(recording, "showKeyHUD") ?? true,
                Countdown = ReadBool(recording, "countdownEnabled") ?? true, AutoZoom = ReadBool(recording, "autoZoomEnabled") ?? false,
                Intensity = Math.Clamp(ReadInt(recording, "windowsZoomIntensity") ?? 1, 0, 2), Sensitivity = Math.Clamp(ReadInt(recording, "windowsZoomSensitivity") ?? 1, 0, 2),
                HighQuality = ReadString(recording, "quality") != "low", Directory = ReadString(recording, "outputDirectoryPath") ?? "",
                Microphone = ReadBool(recording, "microphoneEnabled") ?? false,
                SystemAudio = ReadBool(recording, "recordSystemAudio") ?? false,
                AskOutputPath = ReadBool(recording, "askOutputPathEveryTime") ?? true,
            },
            ExportDirectoryPath = ReadString(root, "exportDirectoryPath")?.Trim() ?? "",
            CollageLayout = Math.Clamp(ReadInt(root, "windowsCollageLayout") ?? 7, 0, 9), CollageAspect = Math.Clamp(ReadInt(root, "windowsCollageAspect") ?? 0, 0, 4),
            CollageScale = Math.Clamp(ReadInt(root, "windowsCollageScale") ?? 1, 1, 3), CollageGap = Math.Clamp(ReadInt(root, "windowsCollageGap") ?? 0, 0, 120),
            CollageRadius = Math.Clamp(ReadInt(root, "windowsCollageRadius") ?? 0, 0, 200), CollagePadding = Math.Clamp(ReadInt(root, "windowsCollagePadding") ?? 0, 0, 120), CollageBackground = Math.Clamp(ReadInt(root, "windowsCollageBackground") ?? 0, 0, 2),
            CollageBorder = Math.Clamp(ReadInt(root, "windowsCollageBorder") ?? 0, 0, 40), CollageCanvasRadius = Math.Clamp(ReadInt(root, "windowsCollageCanvasRadius") ?? 0, 0, 200),
            CollageBackgroundColor = (uint)Math.Clamp(ReadLong(root, "windowsCollageBackgroundColor") ?? 0, 0, uint.MaxValue),
            CollageBorderColor = (uint)Math.Clamp(ReadLong(root, "windowsCollageBorderColor") ?? uint.MaxValue, 0, uint.MaxValue),
            CollageBackgroundImage = ReadString(root, "windowsCollageBackgroundImage") ?? "", CollageFavorites = ReadString(root, "windowsCollageFavorites") ?? "",
            ScreenshotSizesByDisplay = ReadString(root, "windowsScreenshotSizesByDisplay") ?? "{}",
            HistoryLimits = limits.IsValid ? limits : ClipboardHistoryLimits.Default,
            AutoCheckUpdates = ReadBool(root, "windowsAutoCheckUpdates") ?? defaults.AutoCheckUpdates,
            AutoInstallUpdates = ReadBool(root, "windowsAutoInstallUpdates") ?? defaults.AutoInstallUpdates,
            IsMonitoringPaused = ReadBool(root, "isMonitoringPaused") ?? defaults.IsMonitoringPaused,
            AutoHidePanels = ReadBool(root, "autoHidePanels") ?? defaults.AutoHidePanels,
            HistoryHotKey = DecodeHotKey(root["historyHotKey"] as JsonObject) ?? defaults.HistoryHotKey,
            ScreenshotHotKey = DecodeHotKey(root["screenshotHotKey"] as JsonObject) ?? defaults.ScreenshotHotKey,
            ScreenshotNumberedAnnotations = screenshot is not null && ReadBool(screenshot, "numberedTextEnabled") == true,
            ScreenshotAnnotationColor = Presentation.AnnotationColors.Decode(screenshot is null ? null : ReadString(screenshot, "annotationColor")) ?? Presentation.AnnotationColors.Default,
            ScreenshotCustomColor = Presentation.AnnotationColors.Decode(screenshot is null ? null : ReadString(screenshot, "customAnnotationColor")),
            ScreenshotRectangleCornerRadius = screenshot?["rectangleCornerRadius"] is JsonValue radius && radius.TryGetValue(out double value) && double.IsFinite(value)
                ? Math.Clamp(value, 0, 40) : 0,
            ScreenshotOutputRadius = ReadDouble(screenshot ?? new(), "cornerRadius", 0, 0, 200),
            ScreenshotPadding = (int)ReadDouble(screenshot ?? new(), "contentPadding", 24, 0, 120),
            ScreenshotShadow = screenshot is not null && ReadBool(screenshot, "shadowEnabled") == true,
            ScreenshotMemory = ReadBool(root, "screenshotMemoryEnabled") ?? true,
            ScreenshotRenumber = ReadBool(screenshot ?? new(), "renumberNumberedTextOnDelete") ?? true,
            ScreenshotElementSnapDelayMs = DecodeElementSnapDelayMs(screenshot),
            ScreenshotBackground = (uint)Math.Clamp(ReadLong(root, "windowsScreenshotBackground") ?? 0, 0, uint.MaxValue),
            ScreenshotStrokeSize = ReadDouble(root, "windowsScreenshotStrokeSize", 4.8, 1, 20),
            ScreenshotTextSize = ReadDouble(root, "windowsScreenshotTextSize", 18, 10, 72),
            TranslationEndpoint = ReadString(root, "translationEndpoint") ?? defaults.TranslationEndpoint,
            TranslationModel = ReadString(root, "translationModel") ?? defaults.TranslationModel,
            OcrHotKey = DecodeHotKey(root["ocrHotKey"] as JsonObject) ?? defaults.OcrHotKey,
            CollageHotKey = DecodeHotKey(root["collageHotKey"] as JsonObject) ?? defaults.CollageHotKey,
            TodoHotKey = DecodeHotKey(root["todoHotKey"] as JsonObject) ?? defaults.TodoHotKey,
            PinHotKey = DecodeHotKey(root["pinHotKey"] as JsonObject) ?? defaults.PinHotKey,
            CopyHotKey = DecodeHotKey(root["copyHotKey"] as JsonObject) ?? defaults.CopyHotKey,
            FavoriteHotKey = DecodeHotKey(root["favoriteHotKey"] as JsonObject) ?? defaults.FavoriteHotKey,
            PreviousRegionHotKey = DecodeHotKey(root["previousScreenshotRegionHotKey"] as JsonObject) ?? defaults.PreviousRegionHotKey,
            NextRegionHotKey = DecodeHotKey(root["nextScreenshotRegionHotKey"] as JsonObject) ?? defaults.NextRegionHotKey,
            Theme = DecodeTheme(ReadString(root, "theme")) ?? defaults.Theme,
            ThemeSurfaceSolidity = DecodeThemeSurfaceSolidity(root["themeSurfaceSolidity"] as JsonObject),
            Language = Localization.AppLocalization.Decode(ReadString(root, "language")),
            HistoryPanelStyle = DecodePanelStyle(ReadString(root, "historyPanelStyle")) ?? defaults.HistoryPanelStyle,
            HistoryPanelPlacement = ReadString(root, "historyPanelPlacement") == "top" ? HistoryPanelPlacement.Top : HistoryPanelPlacement.Bottom,
            HistoryTabs = DecodeHistoryTabs(root["historyTabs"] as JsonObject),
            OpenTodoInHistoryPanel = ReadBool(root, "openTodoInHistoryPanel") ?? defaults.OpenTodoInHistoryPanel,
            LastHistoryTab = DecodeHistoryTab(ReadString(root, "lastHistoryTab")),
            TodoPanelOnLeft = ReadString(root, "todoPanelPlacement") == "left",
            QuickActions = DecodeQuickActions(root["quickActions"] as JsonArray),
        }.NormalizeHistoryTabs();
    }

    /// <summary>把设置写回 <paramref name="original"/> 的副本，未知键原样保留。</summary>
    public static byte[] Encode(AppSettings settings, JsonObject? original = null)
    {
        var root = original?.DeepClone() as JsonObject ?? new JsonObject();
        root["schemaVersion"] = SchemaVersion;
        var recording = root["screenRecordSettings"] as JsonObject ?? new JsonObject();
        var preferences = settings.Recording;
        recording["durationSeconds"] = preferences.Duration; recording["framesPerSecond"] = preferences.Fps; recording["exportFormat"] = preferences.Gif ? "gif" : "mp4";
        recording["showsCursor"] = preferences.Cursor; recording["showClickEffects"] = preferences.Clicks; recording["showKeyHUD"] = preferences.Keys;
        recording["countdownEnabled"] = preferences.Countdown; recording["autoZoomEnabled"] = preferences.AutoZoom;
        recording["windowsZoomIntensity"] = preferences.Intensity; recording["windowsZoomSensitivity"] = preferences.Sensitivity;
        recording["quality"] = preferences.HighQuality ? "high" : "low"; recording["outputDirectoryPath"] = preferences.Directory;
        recording["microphoneEnabled"] = preferences.Microphone;
        recording["recordSystemAudio"] = preferences.SystemAudio;
        recording["askOutputPathEveryTime"] = preferences.AskOutputPath;
        if (root["screenRecordSettings"] is not JsonObject) root["screenRecordSettings"] = recording;
        root["exportDirectoryPath"] = settings.ExportDirectoryPath.Trim();
        root["windowsCollageLayout"] = settings.CollageLayout; root["windowsCollageAspect"] = settings.CollageAspect; root["windowsCollageScale"] = settings.CollageScale;
        root["windowsCollageGap"] = settings.CollageGap; root["windowsCollageRadius"] = settings.CollageRadius; root["windowsCollagePadding"] = settings.CollagePadding; root["windowsCollageBackground"] = settings.CollageBackground;
        root["windowsCollageBorder"] = settings.CollageBorder; root["windowsCollageCanvasRadius"] = settings.CollageCanvasRadius;
        root["windowsCollageBackgroundColor"] = settings.CollageBackgroundColor; root["windowsCollageBorderColor"] = settings.CollageBorderColor;
        root["windowsCollageBackgroundImage"] = settings.CollageBackgroundImage; root["windowsCollageFavorites"] = settings.CollageFavorites;
        root["windowsScreenshotSizesByDisplay"] = settings.ScreenshotSizesByDisplay;
        root["historyLimits"] = EncodeLimits(settings.HistoryLimits);
        root["windowsAutoCheckUpdates"] = settings.AutoCheckUpdates;
        root["windowsAutoInstallUpdates"] = settings.AutoInstallUpdates;
        root["isMonitoringPaused"] = settings.IsMonitoringPaused;
        root["autoHidePanels"] = settings.AutoHidePanels;
        root["historyHotKey"] = EncodeHotKey(settings.HistoryHotKey);
        root["screenshotHotKey"] = EncodeHotKey(settings.ScreenshotHotKey);
        var screenshot = root["screenshotStyle"] as JsonObject ?? new JsonObject();
        screenshot["numberedTextEnabled"] = settings.ScreenshotNumberedAnnotations;
        screenshot["annotationColor"] = Presentation.AnnotationColors.Encode(settings.ScreenshotAnnotationColor);
        if (settings.ScreenshotCustomColor is { } custom) screenshot["customAnnotationColor"] = Presentation.AnnotationColors.Encode(custom);
        else screenshot.Remove("customAnnotationColor");
        screenshot["rectangleCornerRadius"] = Math.Clamp(FiniteOr(settings.ScreenshotRectangleCornerRadius, 0), 0, 40);
        screenshot["cornerRadius"] = Math.Clamp(FiniteOr(settings.ScreenshotOutputRadius, 0), 0, 200);
        screenshot["contentPadding"] = settings.ScreenshotPadding;
        screenshot["shadowEnabled"] = settings.ScreenshotShadow;
        root["screenshotMemoryEnabled"] = settings.ScreenshotMemory;
        screenshot["renumberNumberedTextOnDelete"] = settings.ScreenshotRenumber;
        screenshot["elementSnapDelayMilliseconds"] = Presentation.CaptureElementPolicy.ClampSnapDelayMs(settings.ScreenshotElementSnapDelayMs);
        root["windowsScreenshotBackground"] = settings.ScreenshotBackground;
        root["windowsScreenshotStrokeSize"] = Math.Clamp(FiniteOr(settings.ScreenshotStrokeSize, 4.8), 1, 20);
        root["windowsScreenshotTextSize"] = Math.Clamp(FiniteOr(settings.ScreenshotTextSize, 18), 10, 72);
        root["translationEndpoint"] = settings.TranslationEndpoint;
        root["translationModel"] = settings.TranslationModel;
        root["ocrHotKey"] = EncodeHotKey(settings.OcrHotKey);
        root["collageHotKey"] = EncodeHotKey(settings.CollageHotKey);
        root["todoHotKey"] = EncodeHotKey(settings.TodoHotKey);
        root["pinHotKey"] = EncodeHotKey(settings.PinHotKey);
        root["copyHotKey"] = EncodeHotKey(settings.CopyHotKey);
        root["favoriteHotKey"] = EncodeHotKey(settings.FavoriteHotKey);
        root["previousScreenshotRegionHotKey"] = EncodeHotKey(settings.PreviousRegionHotKey);
        root["nextScreenshotRegionHotKey"] = EncodeHotKey(settings.NextRegionHotKey);
        if (root["screenshotStyle"] is not JsonObject) root["screenshotStyle"] = screenshot;
        root["theme"] = EncodeTheme(settings.Theme);
        EncodeThemeSurfaceSolidity(root, settings.ThemeSurfaceSolidity);
        root["language"] = Localization.AppLocalization.Encode(settings.Language);
        root["historyPanelStyle"] = settings.HistoryPanelStyle switch
        {
            HistoryPanelStyle.Clothesline => "clothesline",
            HistoryPanelStyle.Cursor => "cursor",
            _ => "cards",
        };
        root["historyPanelPlacement"] = settings.HistoryPanelPlacement == HistoryPanelPlacement.Top ? "top" : "bottom";
        var normalizedSettings = settings.NormalizeHistoryTabs();
        EncodeHistoryTabs(root, normalizedSettings.HistoryTabs);
        root["openTodoInHistoryPanel"] = normalizedSettings.OpenTodoInHistoryPanel;
        if (normalizedSettings.LastHistoryTab is { } lastHistoryTab)
            root["lastHistoryTab"] = lastHistoryTab.RawValue();
        else
            root.Remove("lastHistoryTab");
        root["todoPanelPlacement"] = settings.TodoPanelOnLeft ? "left" : "right";
        root.Remove("showHistoryInspector");
        root["quickActions"] = new JsonArray(settings.QuickActions.Select(binding => (JsonNode)new JsonObject
        {
            ["id"] = binding.Id.ToString("D").ToUpperInvariant(),
            ["action"] = binding.Action.ToString().ToLowerInvariant(),
            ["source"] = binding.Source.ToString().ToLowerInvariant(),
            ["position"] = binding.Position,
            ["hotKey"] = EncodeHotKey(binding.HotKey),
        }).ToArray());
        return JsonSerializer.SerializeToUtf8Bytes(root, SettingsJsonContext.Default.JsonObject);
    }

    /// <summary>忽略不完整的规则，保留有效规则及其固定 ID。</summary>
    private static IReadOnlyList<QuickActionBinding> DecodeQuickActions(JsonArray? nodes)
    {
        if (nodes is null || nodes.Count == 0) return Array.Empty<QuickActionBinding>();
        var bindings = new List<QuickActionBinding>();
        foreach (var node in nodes.OfType<JsonObject>())
        {
            if (!Guid.TryParse(ReadString(node, "id"), out var id) || bindings.Any(binding => binding.Id == id)) continue;
            var position = ReadInt(node, "position");
            var action = ReadString(node, "action");
            var source = ReadString(node, "source");
            if (position is not (>= 1 and <= 5) || action is not ("paste" or "download" or "pin") ||
                source is not ("all" or "text" or "image" or "favorites")) continue;
            bindings.Add(new QuickActionBinding
            {
                Id = id,
                Position = position.Value,
                Action = action switch { "download" => QuickAction.Download, "pin" => QuickAction.Pin, _ => QuickAction.Paste },
                Source = source switch
                {
                    "text" => QuickActionSource.Text,
                    "image" => QuickActionSource.Image,
                    "favorites" => QuickActionSource.Favorites,
                    _ => QuickActionSource.All,
                },
                HotKey = DecodeHotKey(node["hotKey"] as JsonObject) ?? HotKey.Unset,
            });
        }
        return bindings.Count == 0 ? Array.Empty<QuickActionBinding>() : bindings;
    }

    private static ClipboardHistoryLimits DecodeLimits(JsonObject? node)
    {
        var d = ClipboardHistoryLimits.Default;
        if (node is null) return d;
        return new ClipboardHistoryLimits
        {
            RetentionDays = ReadInt(node, "retentionDays") ?? d.RetentionDays,
            MaximumRecordCount = ReadInt(node, "maximumRecordCount") ?? d.MaximumRecordCount,
            MaximumTextItemBytes = ReadInt(node, "maximumTextItemBytes") ?? d.MaximumTextItemBytes,
            MaximumTotalTextBytes = ReadLong(node, "maximumTotalTextBytes") ?? d.MaximumTotalTextBytes,
            MaximumImageBytes = ReadLong(node, "maximumImageBytes") ?? d.MaximumImageBytes,
            MaximumImagePixels = ReadLong(node, "maximumImagePixels") ?? d.MaximumImagePixels,
            MaximumImageDiskBytes = ReadLong(node, "maximumImageDiskBytes") ?? d.MaximumImageDiskBytes,
        };
    }

    private static JsonObject EncodeLimits(ClipboardHistoryLimits limits) => new()
    {
        ["retentionDays"] = limits.RetentionDays,
        ["maximumRecordCount"] = limits.MaximumRecordCount,
        ["maximumTextItemBytes"] = limits.MaximumTextItemBytes,
        ["maximumTotalTextBytes"] = limits.MaximumTotalTextBytes,
        ["maximumImageBytes"] = limits.MaximumImageBytes,
        ["maximumImagePixels"] = limits.MaximumImagePixels,
        ["maximumImageDiskBytes"] = limits.MaximumImageDiskBytes,
    };

    private static HotKey? DecodeHotKey(JsonObject? node)
    {
        if (node is null) return null;
        var keyCode = ReadLong(node, "keyCode");
        var modifiers = ReadLong(node, "modifierFlags");
        if (keyCode is null || modifiers is null) return null;
        if (keyCode is < 0 or > uint.MaxValue || modifiers is < 0 or > uint.MaxValue) return null;
        return new HotKey((uint)keyCode, (uint)modifiers);
    }

    private static JsonObject EncodeHotKey(HotKey hotKey) => new()
    {
        ["keyCode"] = hotKey.KeyCode,
        ["modifierFlags"] = hotKey.Modifiers,
    };

    private static AppTheme? DecodeTheme(string? value)
    {
        if (string.IsNullOrEmpty(value)) return null;
        if (value.Equals("system", StringComparison.OrdinalIgnoreCase)) return AppTheme.System;
        if (value.Equals("ink", StringComparison.OrdinalIgnoreCase)) return AppTheme.Ink;
        if (value.Equals("paper", StringComparison.OrdinalIgnoreCase)) return AppTheme.Paper;
        if (value.Equals("blueprint", StringComparison.OrdinalIgnoreCase)) return AppTheme.Blueprint;
        if (value.Equals("glass", StringComparison.OrdinalIgnoreCase)) return AppTheme.Glass;
        if (value.Equals("pixel", StringComparison.OrdinalIgnoreCase)) return AppTheme.Pixel;
        if (value.Equals("brutalism", StringComparison.OrdinalIgnoreCase)) return AppTheme.Brutalism;
        return null;
    }

    private static string EncodeTheme(AppTheme theme) => theme switch
    {
        AppTheme.Ink => "ink",
        AppTheme.Paper => "paper",
        AppTheme.Blueprint => "blueprint",
        AppTheme.Glass => "glass",
        AppTheme.Pixel => "pixel",
        AppTheme.Brutalism => "brutalism",
        _ => "system",
    };

    private static ThemeSurfaceSolidityMap DecodeThemeSurfaceSolidity(JsonObject? node)
    {
        if (node is null || node.Count == 0) return ThemeSurfaceSolidityMap.Empty;
        var map = ThemeSurfaceSolidityMap.Empty;
        foreach (var (key, raw) in node)
        {
            var theme = DecodeTheme(key);
            if (theme is null || theme == AppTheme.System || raw is not JsonValue value) continue;
            double numeric;
            if (value.TryGetValue(out double d)) numeric = d;
            else if (value.TryGetValue(out long l)) numeric = l;
            else continue;
            if (!double.IsFinite(numeric)) continue;
            map = map.With(theme.Value, numeric);
        }
        return map;
    }

    private static void EncodeThemeSurfaceSolidity(JsonObject root, ThemeSurfaceSolidityMap map)
    {
        var node = root["themeSurfaceSolidity"] as JsonObject ?? new JsonObject();
        var knownKeys = new List<string>();
        foreach (var (key, _) in node)
        {
            if (DecodeTheme(key) is not null) knownKeys.Add(key);
        }
        foreach (var key in knownKeys) node.Remove(key);
        foreach (var (theme, value) in map.Entries)
        {
            var clamped = ThemeSurfaceOpacity.Clamped(value);
            if (theme != AppTheme.System && clamped > 0) node[EncodeTheme(theme)] = clamped;
        }
        if (node.Count > 0) root["themeSurfaceSolidity"] = node;
        else root.Remove("themeSurfaceSolidity");
    }

    private static HistoryPanelStyle? DecodePanelStyle(string? value) => value switch
    {
        "cards" => HistoryPanelStyle.Cards,
        "clothesline" => HistoryPanelStyle.Clothesline,
        "cursor" => HistoryPanelStyle.Cursor,
        _ => null,
    };

    private static HistoryTab? DecodeHistoryTab(string? value) =>
        HistoryTabs.TryParse(value, out var tab) ? tab : null;

    private static HistoryTabSettings DecodeHistoryTabs(JsonObject? node)
    {
        if (node is null) return HistoryTabSettings.Default;
        var order = DecodeHistoryTabList(node["order"] as JsonArray);
        var hidden = DecodeHistoryTabList(node["hidden"] as JsonArray);
        return HistoryTabSettings.Create(order, hidden);
    }

    private static List<HistoryTab> DecodeHistoryTabList(JsonArray? array)
    {
        var result = new List<HistoryTab>();
        if (array is null) return result;
        foreach (var item in array)
        {
            if (item is JsonValue value && value.TryGetValue(out string? raw) && HistoryTabs.TryParse(raw, out var tab))
                result.Add(tab);
        }
        return result;
    }

    private static void EncodeHistoryTabs(JsonObject root, HistoryTabSettings tabs)
    {
        var node = root["historyTabs"] as JsonObject ?? new JsonObject();
        node["order"] = new JsonArray(tabs.Order.Select(tab => (JsonNode)JsonValue.Create(tab.RawValue())!).ToArray());
        node["hidden"] = new JsonArray(tabs.Hidden.Select(tab => (JsonNode)JsonValue.Create(tab.RawValue())!).ToArray());
        if (root["historyTabs"] is not JsonObject) root["historyTabs"] = node;
    }

    private static bool? ReadBool(JsonObject node, string key) =>
        node[key] is JsonValue value && value.TryGetValue(out bool result) ? result : null;

    private static double ReadDouble(JsonObject node, string key, double fallback, double minimum, double maximum) =>
        node[key] is JsonValue value && value.TryGetValue(out double result) && double.IsFinite(result) ? Math.Clamp(result, minimum, maximum) : fallback;

    private static string? ReadString(JsonObject node, string key) =>
        node[key] is JsonValue value && value.TryGetValue(out string? result) ? result : null;

    private static long? ReadLong(JsonObject node, string key) =>
        node[key] is JsonValue value && value.TryGetValue(out long result) ? result : null;

    private static double FiniteOr(double value, double fallback) => double.IsFinite(value) ? value : fallback;

    private static int? ReadInt(JsonObject node, string key) =>
        ReadLong(node, key) is long value && value is >= int.MinValue and <= int.MaxValue ? (int)value : null;

    private static int DecodeElementSnapDelayMs(JsonObject? screenshot)
    {
        if (screenshot?["elementSnapDelayMilliseconds"] is not JsonValue value)
            return Presentation.CaptureElementPolicy.DefaultSnapDelayMs;
        if (value.TryGetValue(out long integer))
            return Presentation.CaptureElementPolicy.ClampSnapDelayMs((int)Math.Clamp(integer, int.MinValue, int.MaxValue));
        if (value.TryGetValue(out double numeric) && double.IsFinite(numeric))
            return Presentation.CaptureElementPolicy.ClampSnapDelayMs((int)Math.Round(numeric));
        return Presentation.CaptureElementPolicy.DefaultSnapDelayMs;
    }
}
