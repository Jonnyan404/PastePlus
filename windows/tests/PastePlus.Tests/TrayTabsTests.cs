using PastePlus.Core.Models;
using PastePlus.Core.Presentation;

namespace PastePlus.Tests;

public class TrayTabsTests
{
    [Fact]
    public void TabsUseIndependentQueriesAndOnlyShippedFeatures()
    {
        Assert.Equal(5, Enum.GetValues<TrayTab>().Length);
        Assert.True(TrayTab.Favorites.Query().FavoritesOnly);
        Assert.Equal(HistoryFilter.TextAndLink, TrayTab.Text.Query().Filter);
        Assert.Equal(HistoryFilter.Image, TrayTab.Images.Query().Filter);
        Assert.Equal(30, TrayTab.Images.Query().Limit);
        Assert.All(Enum.GetValues<TrayTab>(), tab => Assert.False(string.IsNullOrWhiteSpace(tab.Title())));
    }
}
