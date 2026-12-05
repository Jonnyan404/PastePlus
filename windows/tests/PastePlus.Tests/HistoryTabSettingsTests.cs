using System.Text;
using System.Text.Json.Nodes;
using PastePlus.Core.Localization;
using PastePlus.Core.Models;
using PastePlus.Core.Services;
using PastePlus.Core.Settings;
using PastePlus.Core.Storage;

namespace PastePlus.Tests;

public class HistoryTabSettingsTests
{
    [Fact]
    public void DefaultsAndTabMetadataMatchUnifiedTabs()
    {
        var defaults = HistoryTabSettings.Default;
        Assert.Equal(7, HistoryTabs.AllTabs.Count);
        Assert.Equal(HistoryTabs.AllTabs, defaults.Order);
        Assert.Empty(defaults.Hidden);
        Assert.Equal(HistoryTabs.AllTabs, defaults.VisibleTabs);
        Assert.True(defaults.ContainsTodos);
        Assert.Equal(HistoryTab.All, defaults.DefaultTab);
        Assert.Equal(HistoryTab.All, defaults.DefaultReturnTab);

        var expectedRaw = new Dictionary<HistoryTab, string>
        {
            [HistoryTab.All] = "all",
            [HistoryTab.Favorites] = "favorites",
            [HistoryTab.Text] = "text",
            [HistoryTab.Link] = "link",
            [HistoryTab.Image] = "image",
            [HistoryTab.Todos] = "todos",
            [HistoryTab.QrCodes] = "qrCodes",
        };
        foreach (var (tab, raw) in expectedRaw)
        {
            Assert.Equal(raw, tab.RawValue());
            Assert.True(HistoryTabs.TryParse(raw, out var parsed));
            Assert.Equal(tab, parsed);
        }

        Assert.False(HistoryTabs.TryParse(null, out _));
        Assert.False(HistoryTabs.TryParse("", out _));
        Assert.False(HistoryTabs.TryParse("qrcodes", out _));
        Assert.False(HistoryTabs.TryParse("unknown", out _));

        using (WithResolvedLanguage(ResolvedAppLanguage.ZhHans))
        {
            Assert.Equal("全部", HistoryTab.All.Title());
            Assert.Equal("收藏", HistoryTab.Favorites.Title());
            Assert.Equal("文本", HistoryTab.Text.Title());
            Assert.Equal("链接", HistoryTab.Link.Title());
            Assert.Equal("图片", HistoryTab.Image.Title());
            Assert.Equal("待办", HistoryTab.Todos.Title());
            Assert.Equal("二维码", HistoryTab.QrCodes.Title());
            Assert.All(HistoryTabs.AllTabs, tab => Assert.False(string.IsNullOrWhiteSpace(tab.Subtitle())));
        }

        using (WithResolvedLanguage(ResolvedAppLanguage.En))
        {
            Assert.Equal("All", HistoryTab.All.Title());
            Assert.Equal("Favorites", HistoryTab.Favorites.Title());
            Assert.Equal("Text", HistoryTab.Text.Title());
            Assert.Equal("Links", HistoryTab.Link.Title());
            Assert.Equal("Images", HistoryTab.Image.Title());
            Assert.Equal("Todos", HistoryTab.Todos.Title());
            Assert.Equal("QR", HistoryTab.QrCodes.Title());
            Assert.All(HistoryTabs.AllTabs, tab => Assert.False(string.IsNullOrWhiteSpace(tab.Subtitle())));
        }

        Assert.True(HistoryTab.All.ShowsHistoryRecords());
        Assert.True(HistoryTab.Favorites.ShowsHistoryRecords());
        Assert.True(HistoryTab.Text.ShowsHistoryRecords());
        Assert.True(HistoryTab.Link.ShowsHistoryRecords());
        Assert.True(HistoryTab.Image.ShowsHistoryRecords());
        Assert.False(HistoryTab.Todos.ShowsHistoryRecords());
        Assert.False(HistoryTab.QrCodes.ShowsHistoryRecords());

        Assert.True(HistoryTab.Favorites.ShowsGroupCards());
        Assert.All(HistoryTabs.AllTabs.Where(t => t != HistoryTab.Favorites), t => Assert.False(t.ShowsGroupCards()));
        Assert.All(HistoryTabs.AllTabs, t => Assert.Equal(t.ShowsHistoryRecords(), t.AllowsRecordSelection()));

        Assert.Equal(HistoryFilter.All, HistoryTab.All.QueryFilter());
        Assert.Equal(HistoryFilter.All, HistoryTab.Favorites.QueryFilter());
        Assert.Equal(HistoryFilter.Text, HistoryTab.Text.QueryFilter());
        Assert.Equal(HistoryFilter.Link, HistoryTab.Link.QueryFilter());
        Assert.Equal(HistoryFilter.Image, HistoryTab.Image.QueryFilter());
        Assert.Equal(HistoryFilter.All, HistoryTab.Todos.QueryFilter());
        Assert.Equal(HistoryFilter.All, HistoryTab.QrCodes.QueryFilter());

        Assert.True(HistoryTab.Favorites.FavoritesOnly());
        Assert.False(HistoryTab.All.FavoritesOnly());

        var imageQuery = HistoryTab.Image.ToTrayQuery("cat", 10);
        Assert.Equal("cat", imageQuery.Text);
        Assert.Equal(HistoryFilter.Image, imageQuery.Filter);
        Assert.False(imageQuery.FavoritesOnly);
        Assert.Equal(10, imageQuery.Offset);
        Assert.Equal(30, imageQuery.Limit);

        var favQuery = HistoryTab.Favorites.ToTrayQuery();
        Assert.Equal(HistoryFilter.All, favQuery.Filter);
        Assert.True(favQuery.FavoritesOnly);
        Assert.Equal(40, favQuery.Limit);
    }

    [Fact]
    public void NormalizationDeduplicatesAppendsMissingAndSortsHiddenByOrder()
    {
        var settings = HistoryTabSettings.Create(
            order: [HistoryTab.Image, HistoryTab.Text, HistoryTab.Image, (HistoryTab)999],
            hidden: [HistoryTab.QrCodes, HistoryTab.Text, HistoryTab.QrCodes, (HistoryTab)999]);

        Assert.Equal(
            [HistoryTab.Image, HistoryTab.Text, HistoryTab.All, HistoryTab.Favorites, HistoryTab.Link, HistoryTab.Todos, HistoryTab.QrCodes],
            settings.Order);
        Assert.Equal([HistoryTab.Text, HistoryTab.QrCodes], settings.Hidden);
        Assert.Equal(
            [HistoryTab.Image, HistoryTab.All, HistoryTab.Favorites, HistoryTab.Link, HistoryTab.Todos],
            settings.VisibleTabs);
    }

    [Fact]
    public void LastVisibleTabCannotBeHiddenIncludingAllHiddenInput()
    {
        var allHidden = HistoryTabSettings.Create(
            order: [HistoryTab.Link, HistoryTab.All],
            hidden: HistoryTabs.AllTabs);

        Assert.Equal([HistoryTab.Link], allHidden.VisibleTabs);
        Assert.Equal(HistoryTab.Link, allHidden.DefaultTab);
        Assert.Equal(HistoryTab.Link, allHidden.DefaultReturnTab);
        Assert.False(allHidden.CanHide(HistoryTab.Link));
        Assert.Equal(allHidden, allHidden.SetVisible(HistoryTab.Link, false));

        var twoVisible = allHidden.SetVisible(HistoryTab.Image, true);
        Assert.True(twoVisible.CanHide(HistoryTab.Link));
        Assert.True(twoVisible.CanHide(HistoryTab.Image));
        var oneVisible = twoVisible.SetVisible(HistoryTab.Link, false);
        Assert.Equal([HistoryTab.Image], oneVisible.VisibleTabs);
        Assert.False(oneVisible.CanHide(HistoryTab.Image));
        Assert.Equal(oneVisible, oneVisible.SetVisible(HistoryTab.Image, false));
    }

    [Fact]
    public void ReorderPreservesHiddenStateAndReEnablingKeepsPosition()
    {
        var hiddenTodos = HistoryTabSettings.Default.SetVisible(HistoryTab.Todos, false);
        Assert.False(hiddenTodos.IsVisible(HistoryTab.Todos));

        var moved = hiddenTodos.Move(HistoryTab.Todos, 1);
        Assert.Equal(HistoryTab.Todos, moved.Order[1]);
        Assert.False(moved.IsVisible(HistoryTab.Todos));
        Assert.Equal([HistoryTab.Todos], moved.Hidden);

        var reEnabled = moved.SetVisible(HistoryTab.Todos, true);
        Assert.True(reEnabled.IsVisible(HistoryTab.Todos));
        Assert.Equal(HistoryTab.Todos, reEnabled.Order[1]);
        Assert.Equal(HistoryTab.Todos, reEnabled.VisibleTabs[1]);

        var movedBy = reEnabled.MoveBy(HistoryTab.Todos, 2);
        Assert.Equal(HistoryTab.Todos, movedBy.Order[3]);

        // Clamping out-of-range moves.
        var movedToStart = movedBy.MoveBy(HistoryTab.Todos, -100);
        Assert.Equal(HistoryTab.Todos, movedToStart.Order[0]);
        var movedToEnd = movedToStart.Move(HistoryTab.Todos, 100);
        Assert.Equal(HistoryTab.Todos, movedToEnd.Order[^1]);
    }

    [Fact]
    public void NavigationHelpersResolveAdvanceShortcutAndDefaultReturnTab()
    {
        var tabs = HistoryTabSettings.Create(
            order: [HistoryTab.Favorites, HistoryTab.All, HistoryTab.Text, HistoryTab.Image, HistoryTab.Link, HistoryTab.Todos, HistoryTab.QrCodes],
            hidden: [HistoryTab.Text, HistoryTab.Link, HistoryTab.Todos, HistoryTab.QrCodes]);

        // Visible: [Favorites, All, Image]
        Assert.Equal([HistoryTab.Favorites, HistoryTab.All, HistoryTab.Image], tabs.VisibleTabs);
        Assert.Equal(HistoryTab.Favorites, tabs.DefaultTab);
        Assert.Equal(HistoryTab.All, tabs.DefaultReturnTab);

        // When All is hidden, DefaultReturnTab falls back to DefaultTab.
        var withoutAll = tabs.SetVisible(HistoryTab.All, false);
        Assert.Equal(HistoryTab.Favorites, withoutAll.DefaultTab);
        Assert.Equal(HistoryTab.Favorites, withoutAll.DefaultReturnTab);

        // ResolveTab
        Assert.Equal(HistoryTab.Image, tabs.ResolveTab(HistoryTab.Image));
        Assert.Equal(HistoryTab.Favorites, tabs.ResolveTab(HistoryTab.Text));
        Assert.Equal(HistoryTab.Favorites, tabs.ResolveTab(null));

        // AdvanceTab forward / backward / wrap / hidden current
        Assert.Equal(HistoryTab.All, tabs.AdvanceTab(HistoryTab.Favorites, 1));
        Assert.Equal(HistoryTab.Favorites, tabs.AdvanceTab(HistoryTab.Image, 1));
        Assert.Equal(HistoryTab.Image, tabs.AdvanceTab(HistoryTab.Favorites, -1));
        Assert.Equal(HistoryTab.All, tabs.AdvanceTab(HistoryTab.Image, -1));
        Assert.Equal(HistoryTab.All, tabs.AdvanceTab(HistoryTab.Favorites, 4));
        Assert.Equal(HistoryTab.Image, tabs.AdvanceTab(HistoryTab.Favorites, -4));
        Assert.Equal(HistoryTab.Favorites, tabs.AdvanceTab(HistoryTab.Text, 1));
        Assert.Equal(HistoryTab.Favorites, tabs.AdvanceTab(HistoryTab.Text, 0));
        Assert.Equal(HistoryTab.Image, tabs.AdvanceTab(HistoryTab.Text, -1));

        // TabAtShortcutNumber (1-based)
        Assert.Null(tabs.TabAtShortcutNumber(0));
        Assert.Equal(HistoryTab.Favorites, tabs.TabAtShortcutNumber(1));
        Assert.Equal(HistoryTab.All, tabs.TabAtShortcutNumber(2));
        Assert.Equal(HistoryTab.Image, tabs.TabAtShortcutNumber(3));
        Assert.Null(tabs.TabAtShortcutNumber(4));
    }

    [Fact]
    public void StructuralEqualityWorksForHistoryTabSettingsAndAppSettings()
    {
        var first = HistoryTabSettings.Create(
            [HistoryTab.Todos, HistoryTab.All],
            [HistoryTab.QrCodes, HistoryTab.Link]);
        var second = HistoryTabSettings.Create(
            [HistoryTab.Todos, HistoryTab.All],
            [HistoryTab.Link, HistoryTab.QrCodes]);
        var differentOrder = HistoryTabSettings.Create(
            [HistoryTab.All, HistoryTab.Todos],
            [HistoryTab.Link, HistoryTab.QrCodes]);
        var differentHidden = HistoryTabSettings.Create(
            [HistoryTab.Todos, HistoryTab.All],
            [HistoryTab.Link]);

        Assert.Equal(first, second);
        Assert.True(first == second);
        Assert.False(first != second);
        Assert.Equal(first.GetHashCode(), second.GetHashCode());

        Assert.NotEqual(first, differentOrder);
        Assert.NotEqual(first, differentHidden);
        Assert.True(first != differentOrder);

        var app1 = new AppSettings { HistoryTabs = first, OpenTodoInHistoryPanel = true, LastHistoryTab = HistoryTab.Todos };
        var app2 = new AppSettings { HistoryTabs = second, OpenTodoInHistoryPanel = true, LastHistoryTab = HistoryTab.Todos };
        var app3 = new AppSettings { HistoryTabs = differentOrder, OpenTodoInHistoryPanel = true, LastHistoryTab = HistoryTab.Todos };

        Assert.Equal(app1, app2);
        Assert.Equal(app1.GetHashCode(), app2.GetHashCode());
        Assert.NotEqual(app1, app3);
    }

    [Fact]
    public void SettingsCodecRoundTripsExactJsonKeysAndHandlesLegacyAndUnknownValues()
    {
        // Legacy payload without new keys falls back to defaults.
        var legacy = SettingsCodec.Decode(SettingsCodec.Parse("""{"theme": "ink"}"""u8.ToArray()));
        Assert.Equal(HistoryTabSettings.Default, legacy.HistoryTabs);
        Assert.False(legacy.OpenTodoInHistoryPanel);
        Assert.Null(legacy.LastHistoryTab);

        // Unknown raw values are dropped; all-hidden JSON keeps first tab visible; openTodoInHistoryPanel clamps when todos hidden.
        var dirtyJson = Encoding.UTF8.GetBytes("""
        {
          "futureRootKey": "keep-me",
          "historyTabs": {
            "order": ["qrCodes", "unknownTab", "qrCodes", "todos", "all"],
            "hidden": ["all", "favorites", "text", "link", "image", "todos", "qrCodes", "futureTab"],
            "futureChildKey": 123
          },
          "openTodoInHistoryPanel": true,
          "lastHistoryTab": "futureTab"
        }
        """);
        var dirtyRoot = SettingsCodec.Parse(dirtyJson);
        var decodedDirty = SettingsCodec.Decode(dirtyRoot);

        Assert.Equal(HistoryTab.QrCodes, decodedDirty.HistoryTabs.Order[0]);
        Assert.Equal([HistoryTab.QrCodes], decodedDirty.HistoryTabs.VisibleTabs);
        Assert.False(decodedDirty.HistoryTabs.ContainsTodos);
        Assert.False(decodedDirty.OpenTodoInHistoryPanel);
        Assert.Null(decodedDirty.LastHistoryTab);

        // Full round-trip with valid custom state.
        var customTabs = HistoryTabSettings.Default
            .Move(HistoryTab.Todos, 1)
            .SetVisible(HistoryTab.QrCodes, false);
        var custom = new AppSettings
        {
            HistoryTabs = customTabs,
            OpenTodoInHistoryPanel = true,
            LastHistoryTab = HistoryTab.Todos,
        };

        var encodedRoot = SettingsCodec.Parse(SettingsCodec.Encode(custom, dirtyRoot));
        Assert.Equal("keep-me", encodedRoot["futureRootKey"]!.GetValue<string>());
        Assert.Equal(123, encodedRoot["historyTabs"]!["futureChildKey"]!.GetValue<int>());
        var encodedOrder = encodedRoot["historyTabs"]!["order"]!.AsArray().Select(n => n!.GetValue<string>()).ToArray();
        var encodedHidden = encodedRoot["historyTabs"]!["hidden"]!.AsArray().Select(n => n!.GetValue<string>()).ToArray();
        Assert.Equal(["all", "todos", "favorites", "text", "link", "image", "qrCodes"], encodedOrder);
        Assert.Equal(["qrCodes"], encodedHidden);
        Assert.True(encodedRoot["openTodoInHistoryPanel"]!.GetValue<bool>());
        Assert.Equal("todos", encodedRoot["lastHistoryTab"]!.GetValue<string>());

        var roundTripped = SettingsCodec.Decode(encodedRoot);
        Assert.Equal(custom, roundTripped);

        // Encoding with null LastHistoryTab removes key from JSON root.
        var cleared = custom with { LastHistoryTab = null };
        var clearedRoot = SettingsCodec.Parse(SettingsCodec.Encode(cleared, encodedRoot));
        Assert.False(clearedRoot.ContainsKey("lastHistoryTab"));
        Assert.Null(SettingsCodec.Decode(clearedRoot).LastHistoryTab);
    }

    [Fact]
    public void SettingsServiceAutoDisablesOpenTodoInHistoryPanelWhenTodosHiddenAndKeepsItOffWhenReEnabled()
    {
        using var dir = new TestData.TempDirectory();
        var clock = new ManualClock(new DateTimeOffset(2026, 12, 4, 15, 0, 0, TimeSpan.Zero));
        var images = new ImageFileStore(dir.File("Images"));
        using var store = HistoryStore.Open(dir.File("database.sqlite3"), images, clock);
        var service = new SettingsService(store);

        service.Update(s => s with { OpenTodoInHistoryPanel = true });
        Assert.True(service.Current.OpenTodoInHistoryPanel);

        // Hiding Todos auto-disables OpenTodoInHistoryPanel.
        service.Update(s => s with { HistoryTabs = s.HistoryTabs.SetVisible(HistoryTab.Todos, false) });
        Assert.False(service.Current.HistoryTabs.ContainsTodos);
        Assert.False(service.Current.OpenTodoInHistoryPanel);

        // Attempting to turn on OpenTodoInHistoryPanel while Todos is hidden is normalized back to false.
        service.Update(s => s with { OpenTodoInHistoryPanel = true });
        Assert.False(service.Current.OpenTodoInHistoryPanel);

        // Re-enabling Todos does NOT automatically turn OpenTodoInHistoryPanel back on.
        service.Update(s => s with { HistoryTabs = s.HistoryTabs.SetVisible(HistoryTab.Todos, true) });
        Assert.True(service.Current.HistoryTabs.ContainsTodos);
        Assert.False(service.Current.OpenTodoInHistoryPanel);

        // Persisted state matches.
        var reloaded = store.LoadSettings();
        Assert.True(reloaded.HistoryTabs.ContainsTodos);
        Assert.False(reloaded.OpenTodoInHistoryPanel);
    }

    [Fact]
    public void TodoShortcutRoutingPolicyCoversAllFourOutcomes()
    {
        var withTodos = HistoryTabSettings.Default;
        var withoutTodos = HistoryTabSettings.Default.SetVisible(HistoryTab.Todos, false);

        // 1. ToggleStandaloneTodoPanel when setting disabled OR Todos tab is hidden.
        Assert.Equal(
            TodoShortcutAction.ToggleStandaloneTodoPanel,
            TodoShortcutRoutingPolicy.Resolve(false, withTodos, historyPanelVisible: false, HistoryTab.All));
        Assert.Equal(
            TodoShortcutAction.ToggleStandaloneTodoPanel,
            TodoShortcutRoutingPolicy.Resolve(false, withTodos, historyPanelVisible: true, HistoryTab.Todos));
        Assert.Equal(
            TodoShortcutAction.ToggleStandaloneTodoPanel,
            TodoShortcutRoutingPolicy.Resolve(true, withoutTodos, historyPanelVisible: false, HistoryTab.All));
        Assert.Equal(
            TodoShortcutAction.ToggleStandaloneTodoPanel,
            TodoShortcutRoutingPolicy.Resolve(true, withoutTodos, historyPanelVisible: true, HistoryTab.All));

        // 2. ShowHistoryOnTodos when enabled, Todos visible, and history panel is hidden.
        Assert.Equal(
            TodoShortcutAction.ShowHistoryOnTodos,
            TodoShortcutRoutingPolicy.Resolve(true, withTodos, historyPanelVisible: false, HistoryTab.All));
        Assert.Equal(
            TodoShortcutAction.ShowHistoryOnTodos,
            TodoShortcutRoutingPolicy.Resolve(true, withTodos, historyPanelVisible: false, HistoryTab.Todos));

        // 3. SwitchVisibleHistoryToTodos when panel is visible on another tab.
        Assert.Equal(
            TodoShortcutAction.SwitchVisibleHistoryToTodos,
            TodoShortcutRoutingPolicy.Resolve(true, withTodos, historyPanelVisible: true, HistoryTab.All));
        Assert.Equal(
            TodoShortcutAction.SwitchVisibleHistoryToTodos,
            TodoShortcutRoutingPolicy.Resolve(true, withTodos, historyPanelVisible: true, HistoryTab.Favorites));

        // 4. HideHistoryPanel when panel is already visible on Todos.
        Assert.Equal(
            TodoShortcutAction.HideHistoryPanel,
            TodoShortcutRoutingPolicy.Resolve(true, withTodos, historyPanelVisible: true, HistoryTab.Todos));
    }

    [Fact]
    public void SettingsServicePersistsLastHistoryTabAndResolvesHiddenTabFallback()
    {
        using var dir = new TestData.TempDirectory();
        var clock = new ManualClock(new DateTimeOffset(2026, 12, 4, 15, 0, 0, TimeSpan.Zero));
        var images = new ImageFileStore(dir.File("Images"));
        using var store = HistoryStore.Open(dir.File("database.sqlite3"), images, clock);
        var service = new SettingsService(store);

        var changeCount = 0;
        service.Changed += (_, _) => changeCount++;

        Assert.Null(service.Current.LastHistoryTab);

        service.Update(s => s with { LastHistoryTab = HistoryTab.Image });
        Assert.Equal(HistoryTab.Image, service.Current.LastHistoryTab);
        Assert.Equal(1, changeCount);
        Assert.Equal(HistoryTab.Image, store.LoadSettings().LastHistoryTab);

        // Updating to the same LastHistoryTab is a no-op and does not raise Changed.
        service.Update(s => s with { LastHistoryTab = HistoryTab.Image });
        Assert.Equal(1, changeCount);

        // Switching to a tab that later gets hidden resolves to DefaultTab and can be persisted cleanly.
        service.Update(s => s with { LastHistoryTab = HistoryTab.Todos });
        service.Update(s => s with { HistoryTabs = s.HistoryTabs.SetVisible(HistoryTab.Todos, false) });
        var resolved = service.Current.HistoryTabs.ResolveTab(service.Current.LastHistoryTab);
        Assert.Equal(service.Current.HistoryTabs.DefaultTab, resolved);
        Assert.NotEqual(HistoryTab.Todos, resolved);

        service.Update(s => s with { LastHistoryTab = resolved });
        Assert.Equal(resolved, store.LoadSettings().LastHistoryTab);

        // Clearing LastHistoryTab back to null persists cleanly.
        service.Update(s => s with { LastHistoryTab = null });
        Assert.Null(store.LoadSettings().LastHistoryTab);
    }
}
