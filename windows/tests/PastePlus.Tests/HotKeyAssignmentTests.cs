using PastePlus.Core.Settings;

namespace PastePlus.Tests;

/// <summary>快捷键分配与 mac HotKeyAssignmentPolicy 相同：后设置的生效，截图快捷键不能被占用。</summary>
public sealed class HotKeyAssignmentTests
{
    private static readonly HotKey CtrlAltP = new(0x50, HotKey.ModControl | HotKey.ModAlt);

    [Fact]
    public void LastAssignmentWinsAndClearsTheOtherSlot()
    {
        var settings = new AppSettings(); // 拼图默认 Ctrl+Alt+P
        var result = HotKeyAssignment.Assign(settings, HotKeySlot.Todo, CtrlAltP);
        Assert.Null(result.BlockedBy);
        Assert.Equal(CtrlAltP, result.Settings.TodoHotKey);
        Assert.False(result.Settings.CollageHotKey.IsAssigned);
        Assert.Equal([HotKeySlot.Collage], result.Cleared);
    }

    [Fact]
    public void ScreenshotHotKeyCannotBeTaken()
    {
        var settings = new AppSettings();
        var result = HotKeyAssignment.Assign(settings, HotKeySlot.History, settings.ScreenshotHotKey);
        Assert.Equal(HotKeySlot.Screenshot, result.BlockedBy);
        Assert.Same(settings, result.Settings);
        // 截图自己可以拿走别人的组合键。
        var taken = HotKeyAssignment.Assign(settings, HotKeySlot.Screenshot, settings.HistoryHotKey);
        Assert.Equal(settings.HistoryHotKey, taken.Settings.ScreenshotHotKey);
        Assert.False(taken.Settings.HistoryHotKey.IsAssigned);
    }

    [Fact]
    public void QuickActionsAndContextualKeysShareTheSameRules()
    {
        using var _ = WithResolvedLanguage(PastePlus.Core.Localization.ResolvedAppLanguage.ZhHans);
        var binding = new QuickActionBinding { HotKey = HotKey.Unset };
        var settings = new AppSettings { QuickActions = [binding] };
        var result = HotKeyAssignment.Assign(settings, new HotKeySlot(HotKeySlotKind.QuickAction, binding.Id), HotKey.PinDefault);
        Assert.Equal(HotKey.PinDefault, Assert.Single(result.Settings.QuickActions).HotKey);
        Assert.False(result.Settings.PinHotKey.IsAssigned);
        Assert.Equal("钉到屏幕", HotKeyAssignment.Title(result.Settings, Assert.Single(result.Cleared)));
        var unset = HotKeyAssignment.Assign(result.Settings, HotKeySlot.Copy, HotKey.Unset);
        Assert.False(unset.Settings.CopyHotKey.IsAssigned);
        Assert.Empty(unset.Cleared);
    }

    [Fact]
    public void SanitizeClearsLaterDuplicates()
    {
        var settings = new AppSettings { TodoHotKey = HotKey.ScreenshotDefault, FavoriteHotKey = HotKey.CopyDefault };
        var (clean, cleared) = HotKeyAssignment.Sanitize(settings);
        Assert.Equal(HotKey.ScreenshotDefault, clean.ScreenshotHotKey);
        Assert.False(clean.TodoHotKey.IsAssigned);
        Assert.Equal(HotKey.CopyDefault, clean.CopyHotKey);
        Assert.False(clean.FavoriteHotKey.IsAssigned);
        Assert.Equal([HotKeySlot.Todo, HotKeySlot.Favorite], cleared);
        Assert.Empty(HotKeyAssignment.Sanitize(new AppSettings()).Cleared);
    }

    [Fact]
    public void ContextualHotKeysRoundTripAndShowWindowsNames()
    {
        var settings = new AppSettings { PinHotKey = new(0x50, HotKey.ModControl | HotKey.ModShift), NextRegionHotKey = HotKey.Unset };
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse(SettingsCodec.Encode(settings, new())));
        Assert.Equal(settings.PinHotKey, decoded.PinHotKey);
        Assert.False(decoded.NextRegionHotKey.IsAssigned);
        Assert.Equal(",", HotKey.PreviousRegionDefault.ToString());
        Assert.Equal("Ctrl+Shift+P", settings.PinHotKey.ToString());
        Assert.True(HotKey.CopyDefault.Matches(0x43, HotKey.ModControl));
        Assert.False(HotKey.CopyDefault.Matches(0x43, HotKey.ModControl | HotKey.ModShift));
    }
}
