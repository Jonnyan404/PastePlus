using PastePlus.Core.Search;

namespace PastePlus.Tests;

public class SearchTextTests
{
    [Theory]
    [InlineData("abc", "a1b2c3", true)]
    [InlineData("abc", "acb", false)]
    [InlineData("剪贴", "剪贴板历史", true)]
    [InlineData("", "anything", true)]
    public void MatchesSubsequence(string query, string value, bool expected)
    {
        Assert.Equal(expected, SearchText.Matches(query, value));
    }

    [Fact]
    public void RanksExactThenContiguousThenFuzzy()
    {
        Assert.Equal(0, SearchText.Rank("abc", "abc"));
        Assert.Equal(1, SearchText.Rank("abc", "xxabcxx"));
        Assert.Equal(2, SearchText.Rank("abc", "a-b-c"));
    }
}
