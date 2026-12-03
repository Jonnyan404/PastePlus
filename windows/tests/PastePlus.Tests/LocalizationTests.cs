using PastePlus.Core.Diagnostics;
using PastePlus.Core.Localization;
using PastePlus.Core.Models;
using PastePlus.Core.Presentation;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Updates;
using Xunit;

namespace PastePlus.Tests;

public sealed class LocalizationTests
{
    [Theory]
    [InlineData(AppLanguage.System, "zh-CN", ResolvedAppLanguage.ZhHans)]
    [InlineData(AppLanguage.System, "zh-Hans", ResolvedAppLanguage.ZhHans)]
    [InlineData(AppLanguage.System, "zh-TW", ResolvedAppLanguage.ZhHans)]
    [InlineData(AppLanguage.System, "zh", ResolvedAppLanguage.ZhHans)]
    [InlineData(AppLanguage.System, "en-US", ResolvedAppLanguage.En)]
    [InlineData(AppLanguage.System, "ja-JP", ResolvedAppLanguage.En)]
    [InlineData(AppLanguage.System, "", ResolvedAppLanguage.En)]
    [InlineData(AppLanguage.ZhHans, "en-US", ResolvedAppLanguage.ZhHans)]
    [InlineData(AppLanguage.En, "zh-CN", ResolvedAppLanguage.En)]
    public void ResolveFollowsPreferenceAndSystemLocale(AppLanguage preference, string locale, ResolvedAppLanguage expected)
    {
        Assert.Equal(expected, AppLocalization.Resolve(preference, locale));
    }

    [Fact]
    public void LanguageCodeRoundTripsAndFallsBackToSystem()
    {
        Assert.Equal("system", AppLocalization.Encode(AppLanguage.System));
        Assert.Equal("zh-Hans", AppLocalization.Encode(AppLanguage.ZhHans));
        Assert.Equal("en", AppLocalization.Encode(AppLanguage.En));
        Assert.Equal(AppLanguage.System, AppLocalization.Decode("system"));
        Assert.Equal(AppLanguage.ZhHans, AppLocalization.Decode("zh-Hans"));
        Assert.Equal(AppLanguage.En, AppLocalization.Decode("en"));
        Assert.Equal(AppLanguage.System, AppLocalization.Decode("unknown"));
        Assert.Equal(AppLanguage.System, AppLocalization.Decode(null));
    }

    [Fact]
    public void SettingsCodecRoundTripsLanguageAndDefaultsLegacyToSystem()
    {
        var legacy = SettingsCodec.Decode(SettingsCodec.Parse("{}"u8.ToArray()));
        Assert.Equal(AppLanguage.System, legacy.Language);

        var en = SettingsCodec.Decode(SettingsCodec.Parse(SettingsCodec.Encode(new AppSettings { Language = AppLanguage.En }, new System.Text.Json.Nodes.JsonObject())));
        Assert.Equal(AppLanguage.En, en.Language);

        var zh = SettingsCodec.Decode(SettingsCodec.Parse(SettingsCodec.Encode(new AppSettings { Language = AppLanguage.ZhHans }, new System.Text.Json.Nodes.JsonObject())));
        Assert.Equal(AppLanguage.ZhHans, zh.Language);
    }

    [Fact]
    public void CoreStringsSwitchCleanlyBetweenChineseAndEnglish()
    {
        var now = new DateTimeOffset(2026, 11, 30, 12, 0, 0, TimeSpan.Zero);
        var textRecord = new ClipboardRecord
        {
            Id = Guid.NewGuid(),
            Kind = ClipboardKind.Text,
            ContentHash = "h",
            Preview = "hello",
            Text = "hello",
            CreatedAt = now.AddMinutes(-5),
            LastUsedAt = now.AddMinutes(-5),
        };
        var binding = new QuickActionBinding { Action = QuickAction.Paste, Source = QuickActionSource.Favorites, Position = 2 };

        using (AppLocalization.WithResolvedLanguage(ResolvedAppLanguage.En))
        {
            Assert.Equal("Just now", TimeLabel.Format(now.AddSeconds(-10), now));
            Assert.Equal("5m ago", TimeLabel.Format(now.AddMinutes(-5), now));
            Assert.Equal("Text", RecordLabels.KindTitle(textRecord));
            Assert.Equal("Starred", TrayTabs.Title(TrayTab.Favorites));
            Assert.Equal("Red", AnnotationColors.Presets[0].Title);
            Assert.Equal("Recent Todos", TodoRecord.DisplayCategory(TodoRecord.DefaultCategory));
            Assert.Equal(TodoRecord.DefaultCategory, TodoRecord.NormalizeCategory("Recent Todos"));
            Assert.Equal(TodoRecord.DefaultCategory, TodoRecord.NormalizeCategory(""));
            Assert.Equal("Paste · Starred · #2", binding.Title);
            Assert.Equal("History", HotKeySlot.History.Title);
            Assert.Equal("OCR", HotKeySlot.Ocr.Title);
            Assert.Equal("Prev Region", HotKeySlot.PreviousRegion.Title);
            Assert.Equal("Next Region", HotKeySlot.NextRegion.Title);
            Assert.Equal("Star", HotKeySlot.Favorite.Title);
            Assert.Equal("PastePlus Feedback 0.11.0", FeedbackMail.Subject("0.11.0"));
            Assert.Contains("Expected Result:", FeedbackMail.Body("0.11.0", "Windows 11"));
            Assert.Equal("1.0 / 2.0 MB · Connection lost, reconnecting…", new DownloadProgress(1024 * 1024, 2 * 1024 * 1024, 0, Reconnecting: true).Describe());
            Assert.Equal("What's New", ReleaseNotesParser.ParseMarkdown("- Fix crash")[0].Title);
        }

        using (AppLocalization.WithResolvedLanguage(ResolvedAppLanguage.ZhHans))
        {
            Assert.Equal("刚刚", TimeLabel.Format(now.AddSeconds(-10), now));
            Assert.Equal("5 分钟前", TimeLabel.Format(now.AddMinutes(-5), now));
            Assert.Equal("文本", RecordLabels.KindTitle(textRecord));
            Assert.Equal("收藏", TrayTabs.Title(TrayTab.Favorites));
            Assert.Equal("红色", AnnotationColors.Presets[0].Title);
            Assert.Equal("最近待办", TodoRecord.DisplayCategory(TodoRecord.DefaultCategory));
            Assert.Equal("最近待办", TodoRecord.NormalizeCategory("最近待办"));
            Assert.Equal("粘贴 · 收藏 · 第 2 项", binding.Title);
            Assert.Equal("历史", HotKeySlot.History.Title);
            Assert.Equal("PastePlus 反馈 0.11.0", FeedbackMail.Subject("0.11.0"));
            Assert.Contains("期望结果：", FeedbackMail.Body("0.11.0", "Windows 11"));
            Assert.Equal("1.0 / 2.0 MB · 连接中断，正在重新连接…", new DownloadProgress(1024 * 1024, 2 * 1024 * 1024, 0, Reconnecting: true).Describe());
            Assert.Equal("更新内容", ReleaseNotesParser.ParseMarkdown("- 修复闪退")[0].Title);
        }
    }
}
