using PastePlus.Core.Services;
using PastePlus.Updates;
using Xunit;

namespace PastePlus.Tests;

public sealed class UpdateReleaseNotesTests
{
    [Fact]
    public void FreshInstallWithoutFlagDoesNotAnnounce()
    {
        Assert.False(UpdateAnnouncementPolicy.ShouldAnnounceUpdate(null, "0.12.0", launchedWithUpdatedFlag: false));
        Assert.False(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("", "0.12.0", launchedWithUpdatedFlag: false));
    }

    [Fact]
    public void UpdatedFlagAlwaysAnnounces()
    {
        Assert.True(UpdateAnnouncementPolicy.ShouldAnnounceUpdate(null, "0.12.0", launchedWithUpdatedFlag: true));
        Assert.True(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("0.12.0", "0.12.0", launchedWithUpdatedFlag: true));
    }

    [Fact]
    public void HigherSemverAnnouncesEvenWithoutFlag()
    {
        Assert.True(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("0.11.0", "0.12.0", launchedWithUpdatedFlag: false));
        Assert.True(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("v0.11.0", "v0.12.1", launchedWithUpdatedFlag: false));
        Assert.True(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("0.9.8", "0.10.0", launchedWithUpdatedFlag: false));
    }

    [Fact]
    public void SameOrOlderVersionDoesNotAnnounceWithoutFlag()
    {
        Assert.False(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("0.12.0", "0.12.0", launchedWithUpdatedFlag: false));
        Assert.False(UpdateAnnouncementPolicy.ShouldAnnounceUpdate("0.12.1", "0.12.0", launchedWithUpdatedFlag: false));
    }

    [Fact]
    public void ParsesMultiSectionMarkdownReleaseNotes()
    {
        var md = """
            ### 新功能

            - 历史面板支持收藏夹。

            ### 修复

            - 修复收藏夹连续点击闪退。
            - 修复跟随光标刷新失败。

            ### 其他

            - 优化了性能。
            """;

        var sections = ReleaseNotesParser.ParseMarkdown(md);
        Assert.Equal(3, sections.Count);
        Assert.Equal("新功能", sections[0].Title);
        Assert.Equal(["历史面板支持收藏夹。"], sections[0].Items);
        Assert.Equal("修复", sections[1].Title);
        Assert.Equal(2, sections[1].Items.Count);
        Assert.Equal("其他", sections[2].Title);
        Assert.Equal(["优化了性能。"], sections[2].Items);
    }

    [Fact]
    public void ParsesEmptyOrHeadinglessMarkdownSafely()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        Assert.Empty(ReleaseNotesParser.ParseMarkdown(null));
        Assert.Empty(ReleaseNotesParser.ParseMarkdown("   \r\n  "));

        var sections = ReleaseNotesParser.ParseMarkdown("- 第一条改动\n* 第二条改动");
        var single = Assert.Single(sections);
        Assert.Equal("更新内容", single.Title);
        Assert.Equal(["第一条改动", "第二条改动"], single.Items);
    }

    [Theory]
    [InlineData("1", true)]
    [InlineData(" 1 ", true)]
    [InlineData("true", true)]
    [InlineData("TRUE", true)]
    [InlineData("yes", true)]
    [InlineData(null, false)]
    [InlineData("", false)]
    [InlineData("0", false)]
    [InlineData("false", false)]
    public void ParsesDisableUpdatesEnvValue(string? raw, bool expected)
    {
        Assert.Equal(expected, UpdateService.IsBackgroundCheckDisabled(raw));
    }
}
