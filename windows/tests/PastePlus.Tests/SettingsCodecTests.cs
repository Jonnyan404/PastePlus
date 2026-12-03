using System.Text;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

public class SettingsCodecTests
{
    [Fact]
    public void EmptyPayloadGivesDefaults()
    {
        var settings = SettingsCodec.Decode(SettingsCodec.Parse(null));
        Assert.Equal(new AppSettings(), settings);
    }

    [Fact]
    public void AnnotationColorsUseMacKeysAndRememberCustomColor()
    {
        // 与 mac 相同：screenshotStyle 里的 annotationColor / customAnnotationColor，预设色写名字，其余写 #RRGGBB。
        var legacy = SettingsCodec.Decode(SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"screenshotStyle": {"annotationColor": "black"}}""")));
        Assert.Equal(0x14141Au, legacy.ScreenshotAnnotationColor);
        Assert.Null(legacy.ScreenshotCustomColor);
        var settings = new AppSettings { ScreenshotAnnotationColor = 0x339966, ScreenshotCustomColor = 0x339966 };
        var json = SettingsCodec.Parse(SettingsCodec.Encode(settings, new System.Text.Json.Nodes.JsonObject()));
        Assert.Equal("#339966", json["screenshotStyle"]!["annotationColor"]!.GetValue<string>());
        var decoded = SettingsCodec.Decode(json);
        Assert.Equal(0x339966u, decoded.ScreenshotAnnotationColor);
        Assert.Equal(0x339966u, decoded.ScreenshotCustomColor);
        Assert.Equal("blue", PastePlus.Core.Presentation.AnnotationColors.Encode(0x337AFF));
        Assert.Equal(AppSettingsDefaults.Color, SettingsCodec.Decode(SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"screenshotStyle": {"annotationColor": "teal"}}"""))).ScreenshotAnnotationColor);
        // 色板去掉黑白；色盘颜色只留一个，与预设重复时不再加。
        Assert.Equal(6, PastePlus.Core.Presentation.AnnotationColors.Swatches(null).Count);
        Assert.DoesNotContain(0xFFFFFFu, PastePlus.Core.Presentation.AnnotationColors.Swatches(null));
        Assert.Equal(7, PastePlus.Core.Presentation.AnnotationColors.Swatches(0x339966).Count);
        Assert.Equal(6, PastePlus.Core.Presentation.AnnotationColors.Swatches(0x337AFF).Count);
    }

    private static class AppSettingsDefaults
    {
        public const uint Color = PastePlus.Core.Presentation.AnnotationColors.Default;
    }

    [Fact]
    public void MissingFieldsFallBackToDefaults()
    {
        var json = SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"isMonitoringPaused": true, "historyLimits": {"retentionDays": 7}}"""));
        var settings = SettingsCodec.Decode(json);

        Assert.True(settings.IsMonitoringPaused);
        Assert.Equal(7, settings.HistoryLimits.RetentionDays);
        Assert.Equal(ClipboardHistoryLimits.Default.MaximumRecordCount, settings.HistoryLimits.MaximumRecordCount);
        Assert.Equal(HotKey.HistoryDefault, settings.HistoryHotKey);
    }

    [Fact]
    public void WrongTypesAndOutOfRangeLimitsFallBackToDefaults()
    {
        var json = SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"autoHidePanels": "yes", "historyLimits": {"maximumRecordCount": 0}}"""));
        var settings = SettingsCodec.Decode(json);

        Assert.True(settings.AutoHidePanels);
        Assert.Equal(ClipboardHistoryLimits.Default, settings.HistoryLimits);
    }

    [Fact]
    public void UnknownKeysSurviveRoundTrip()
    {
        // 模拟未来版本写入的字段：旧版本保存设置时不能把它们弄丢。
        var original = SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"futureSetting": [{"id": "x"}], "theme": "ink"}"""));
        var settings = SettingsCodec.Decode(original) with { AutoHidePanels = false };

        var saved = SettingsCodec.Parse(SettingsCodec.Encode(settings, original));

        Assert.Equal("x", saved["futureSetting"]![0]!["id"]!.GetValue<string>());
        Assert.Equal("ink", saved["theme"]!.GetValue<string>());
        Assert.False(saved["autoHidePanels"]!.GetValue<bool>());
        Assert.Equal(1, saved["schemaVersion"]!.GetValue<int>());
    }

    [Fact]
    public void HotKeyRoundTrips()
    {
        var settings = new AppSettings { HistoryHotKey = new HotKey(0x42, HotKey.ModWin | HotKey.ModShift), ScreenshotHotKey = HotKey.Unset, Theme = AppTheme.Paper };
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse(SettingsCodec.Encode(settings)));
        Assert.Equal(settings, decoded);
    }

    [Fact]
    public void NewerSchemaIsRefused()
    {
        var json = SettingsCodec.Parse(Encoding.UTF8.GetBytes("""{"schemaVersion": 2}"""));
        Assert.Throws<NotSupportedException>(() => SettingsCodec.Decode(json));
    }

    [Fact]
    public void HotKeyDisplayName()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Equal("Ctrl+Alt+V", HotKey.HistoryDefault.ToString());
        Assert.Equal("未设置", HotKey.Unset.ToString());
    }

    [Fact]
    public void HistoryPreferencesAndRulesRoundTrip()
    {
        var binding = new QuickActionBinding
        {
            Action = QuickAction.Download, Source = QuickActionSource.Favorites, Position = 5,
            HotKey = new HotKey(0x35, HotKey.ModControl | HotKey.ModAlt),
        };
        var settings = new AppSettings
        {
            HistoryPanelPlacement = HistoryPanelPlacement.Top, QuickActions = [binding],
        };
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse(SettingsCodec.Encode(settings)));
        Assert.Equal(HistoryPanelPlacement.Top, decoded.HistoryPanelPlacement);
        Assert.Equal(binding, Assert.Single(decoded.QuickActions));
        Assert.Empty(SettingsCodec.Decode(SettingsCodec.Parse("""{"quickActions": []}"""u8.ToArray())).QuickActions);
    }

    [Fact]
    public void InvalidRulesAreSkippedWithoutLosingValidRules()
    {
        var id = Guid.NewGuid().ToString();
        var json = $$"""{"historyPanelPlacement":"unknown","quickActions":[null,{"id":"bad"},{"id":"{{id}}","action":"paste","source":"text","position":2},{"id":"{{id}}","action":"download","source":"all","position":3}]}""";
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse(Encoding.UTF8.GetBytes(json)));
        var rule = Assert.Single(decoded.QuickActions);
        Assert.Equal(2, rule.Position);
        Assert.Equal(HotKey.Unset, rule.HotKey);
        Assert.Equal(HistoryPanelPlacement.Bottom, decoded.HistoryPanelPlacement);
    }

    [Fact]
    public void RemovedInspectorSettingDoesNotReturnAfterSaving()
    {
        var original = SettingsCodec.Parse("""{"showHistoryInspector":true,"futureSetting":42}"""u8.ToArray());
        var saved = SettingsCodec.Parse(SettingsCodec.Encode(SettingsCodec.Decode(original), original));
        Assert.False(saved.ContainsKey("showHistoryInspector"));
        Assert.Equal(42, saved["futureSetting"]!.GetValue<int>());
    }

    [Fact]
    public void ScreenshotNumberingAndRadiusRoundTripWithoutRemovingFutureStyles()
    {
        var original = SettingsCodec.Parse("""{"screenshotStyle":{"numberedTextEnabled":true,"rectangleCornerRadius":18.5,"futureStyle":42}}"""u8.ToArray());
        var settings = SettingsCodec.Decode(original);
        Assert.True(settings.ScreenshotNumberedAnnotations);
        Assert.Equal(18.5, settings.ScreenshotRectangleCornerRadius);
        var saved = SettingsCodec.Parse(SettingsCodec.Encode(settings, original));
        Assert.Equal(settings, SettingsCodec.Decode(saved));
        Assert.Equal(42, saved["screenshotStyle"]!["futureStyle"]!.GetValue<int>());
        Assert.Equal(40, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"rectangleCornerRadius":100}}"""u8.ToArray())).ScreenshotRectangleCornerRadius);
        Assert.Equal(0, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"rectangleCornerRadius":"bad"}}"""u8.ToArray())).ScreenshotRectangleCornerRadius);
    }

    [Fact]
    public void ScreenshotElementSnapDelayRoundTripsClampsAndPreservesSiblings()
    {
        Assert.Equal(0, SettingsCodec.Decode(SettingsCodec.Parse("{}"u8.ToArray())).ScreenshotElementSnapDelayMs);

        var original = SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":260,"futureSnapKey":"keep"}}"""u8.ToArray());
        var decoded = SettingsCodec.Decode(original);
        Assert.Equal(260, decoded.ScreenshotElementSnapDelayMs);

        var saved = SettingsCodec.Parse(SettingsCodec.Encode(decoded with { ScreenshotElementSnapDelayMs = 320 }, original));
        Assert.Equal(320, saved["screenshotStyle"]!["elementSnapDelayMilliseconds"]!.GetValue<int>());
        Assert.Equal("keep", saved["screenshotStyle"]!["futureSnapKey"]!.GetValue<string>());

        Assert.Equal(5, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":5}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
        Assert.Equal(0, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":-30}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
        // 老用户保存过的 140 原样保留，不擅自改成新默认值。
        Assert.Equal(140, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":140}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
        Assert.Equal(1000, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":5000}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
        Assert.Equal(0, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":"bad"}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
        Assert.Equal(0, SettingsCodec.Decode(SettingsCodec.Parse("""{"screenshotStyle":{"elementSnapDelayMilliseconds":null}}"""u8.ToArray())).ScreenshotElementSnapDelayMs);
    }

    [Fact]
    public void ExportDirectoryPathRoundTripsAndPreservesLegacyRecordingSaveSettings()
    {
        // 旧版 JSON 缺少 exportDirectoryPath 时回落为空字符串，原有录屏保存设置原样保留。
        var legacy = SettingsCodec.Decode(SettingsCodec.Parse(Encoding.UTF8.GetBytes(
            """{"screenRecordSettings":{"outputDirectoryPath":"D:\\Videos\\Clips","askOutputPathEveryTime":false}}""")));
        Assert.Equal("", legacy.ExportDirectoryPath);
        Assert.Equal(@"D:\Videos\Clips", legacy.Recording.Directory);
        Assert.False(legacy.Recording.AskOutputPath);

        // 非法类型 / null / 空白均回落为空字符串。
        Assert.Equal("", SettingsCodec.Decode(SettingsCodec.Parse("""{"exportDirectoryPath":123}"""u8.ToArray())).ExportDirectoryPath);
        Assert.Equal("", SettingsCodec.Decode(SettingsCodec.Parse("""{"exportDirectoryPath":null}"""u8.ToArray())).ExportDirectoryPath);
        Assert.Equal("", SettingsCodec.Decode(SettingsCodec.Parse("""{"exportDirectoryPath":"   "}"""u8.ToArray())).ExportDirectoryPath);

        // 正常往返并去掉首尾空白，同时不破坏相邻字段与录屏设置。
        var updated = legacy with { ExportDirectoryPath = @"  D:\Exports\PastePlus  " };
        var encoded = SettingsCodec.Parse(SettingsCodec.Encode(updated));
        Assert.Equal(@"D:\Exports\PastePlus", encoded["exportDirectoryPath"]!.GetValue<string>());
        Assert.Equal(@"D:\Videos\Clips", encoded["screenRecordSettings"]!["outputDirectoryPath"]!.GetValue<string>());
        Assert.False(encoded["screenRecordSettings"]!["askOutputPathEveryTime"]!.GetValue<bool>());

        var decoded = SettingsCodec.Decode(encoded);
        Assert.Equal(@"D:\Exports\PastePlus", decoded.ExportDirectoryPath);
        Assert.Equal(@"D:\Videos\Clips", decoded.Recording.Directory);
        Assert.False(decoded.Recording.AskOutputPath);
    }
}
