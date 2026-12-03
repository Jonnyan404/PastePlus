using PastePlus.Core.Diagnostics;

namespace PastePlus.Tests;

public class FeedbackMailTests
{
    [Fact]
    public void MailtoEncodesSubjectAndBody()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var subject = FeedbackMail.Subject("v0.9.2 (8)");
        var uri = FeedbackMail.MailtoUri(subject, "a+b & c\n第二行");
        var text = uri.AbsoluteUri;
        Assert.StartsWith("mailto:ancient1@agent.qq.com?subject=", text);
        Assert.Contains("a%2Bb%20%26%20c%0D%0A", text);
        Assert.DoesNotContain(" ", text);
        Assert.Equal("PastePlus 反馈 v0.9.2 (8)", subject);
        Assert.Contains("Windows 10.0.26100", FeedbackMail.Body("v0.9.2 (8)", "10.0.26100"));
    }
}
