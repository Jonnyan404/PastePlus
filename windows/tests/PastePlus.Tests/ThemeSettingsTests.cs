using System.Text;
using System.Text.Json.Nodes;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

public class ThemeSettingsTests
{
    [Theory]
    [InlineData(AppTheme.System, "system")]
    [InlineData(AppTheme.Ink, "ink")]
    [InlineData(AppTheme.Paper, "paper")]
    [InlineData(AppTheme.Blueprint, "blueprint")]
    [InlineData(AppTheme.Glass, "glass")]
    [InlineData(AppTheme.Pixel, "pixel")]
    [InlineData(AppTheme.Brutalism, "brutalism")]
    public void AllThemesRoundTripWithMacStrings(AppTheme theme, string expectedJson)
    {
        var settings = new AppSettings { Theme = theme };
        var encoded = SettingsCodec.Parse(SettingsCodec.Encode(settings));
        Assert.Equal(expectedJson, encoded["theme"]!.GetValue<string>());

        var decoded = SettingsCodec.Decode(encoded);
        Assert.Equal(theme, decoded.Theme);
    }

    [Theory]
    [InlineData("unknown")]
    [InlineData("solarized")]
    [InlineData("")]
    public void UnknownThemeFallsBackToSystem(string raw)
    {
        var json = SettingsCodec.Parse(Encoding.UTF8.GetBytes($$"""{"theme":"{{raw}}"}"""));
        var decoded = SettingsCodec.Decode(json);
        Assert.Equal(AppTheme.System, decoded.Theme);
    }

    [Fact]
    public void ThemeDecodeIsCaseInsensitive()
    {
        var json = SettingsCodec.Parse("""{"theme":"GLASS"}"""u8.ToArray());
        Assert.Equal(AppTheme.Glass, SettingsCodec.Decode(json).Theme);
    }

    [Fact]
    public void ThemeSurfaceOpacityMatchesMacBehavior()
    {
        Assert.Equal(0.58, ThemeSurfaceOpacity.Alpha(0.58, 0), precision: 12);
        Assert.Equal(0.75, ThemeSurfaceOpacity.Alpha(0.5, 0.5), precision: 12);
        Assert.Equal(1.0, ThemeSurfaceOpacity.Alpha(0.2, 1), precision: 12);
        Assert.Equal(0.0, ThemeSurfaceOpacity.Clamped(double.NaN));
        Assert.Equal(0.0, ThemeSurfaceOpacity.Clamped(double.PositiveInfinity));
        Assert.Equal(1.0, ThemeSurfaceOpacity.Clamped(3));
        Assert.Equal(0.0, ThemeSurfaceOpacity.Clamped(-1));
        Assert.Equal(0.35, ThemeSurfaceOpacity.Step(0.34), precision: 12);
        Assert.Equal(0.0, ThemeSurfaceOpacity.Step(double.NaN));
        Assert.Equal(1.0, ThemeSurfaceOpacity.Step(2.0));
    }

    [Fact]
    public void MissingSurfaceSolidityDefaultsToEmpty()
    {
        var decoded = SettingsCodec.Decode(SettingsCodec.Parse("""{"theme":"glass"}"""u8.ToArray()));
        Assert.Equal(ThemeSurfaceSolidityMap.Empty, decoded.ThemeSurfaceSolidity);
        Assert.Equal(0, decoded.SurfaceSolidityFor(AppTheme.Glass));
        Assert.Equal(0, decoded.CurrentSurfaceSolidity);
    }

    [Fact]
    public void SurfaceSolidityPersistsPerThemeAndHandlesJsonIntegers()
    {
        var json = SettingsCodec.Parse("""{"theme":"glass","themeSurfaceSolidity":{"glass":1,"ink":0,"blueprint":0.45}}"""u8.ToArray());
        var decoded = SettingsCodec.Decode(json);
        Assert.Equal(1.0, decoded.SurfaceSolidityFor(AppTheme.Glass));
        Assert.Equal(1.0, decoded.CurrentSurfaceSolidity);
        Assert.Equal(0.0, decoded.SurfaceSolidityFor(AppTheme.Ink));
        Assert.Equal(0.45, decoded.SurfaceSolidityFor(AppTheme.Blueprint));

        var saved = SettingsCodec.Parse(SettingsCodec.Encode(decoded));
        var map = Assert.IsType<JsonObject>(saved["themeSurfaceSolidity"]);
        Assert.Equal(1.0, map["glass"]!.GetValue<double>());
        Assert.Equal(0.45, map["blueprint"]!.GetValue<double>());
        Assert.False(map.ContainsKey("ink"));
        Assert.Equal(decoded, SettingsCodec.Decode(saved));
    }

    [Fact]
    public void SystemAndInvalidSurfaceSolidityValuesAreIgnored()
    {
        var raw = new JsonObject
        {
            ["themeSurfaceSolidity"] = new JsonObject
            {
                ["system"] = 0.8,
                ["glass"] = "not-a-number",
                ["paper"] = -0.5,
                ["pixel"] = 2.5,
            },
        };
        var decoded = SettingsCodec.Decode(raw);
        Assert.Equal(0.0, decoded.SurfaceSolidityFor(AppTheme.System));
        Assert.Equal(0.0, decoded.SurfaceSolidityFor(AppTheme.Glass));
        Assert.Equal(0.0, decoded.SurfaceSolidityFor(AppTheme.Paper));
        Assert.Equal(1.0, decoded.SurfaceSolidityFor(AppTheme.Pixel));

        var map = ThemeSurfaceSolidityMap.Empty
            .With(AppTheme.System, 0.9)
            .With(AppTheme.Glass, double.NaN);
        Assert.Equal(ThemeSurfaceSolidityMap.Empty, map);
    }

    [Fact]
    public void UnknownFutureThemeKeysInSurfaceSoliditySurviveRoundTrip()
    {
        var original = SettingsCodec.Parse("""{"theme":"glass","themeSurfaceSolidity":{"glass":0.6,"futureTheme":0.42}}"""u8.ToArray());
        var settings = SettingsCodec.Decode(original);
        Assert.Equal(0.6, settings.SurfaceSolidityFor(AppTheme.Glass));

        // 把已知主题归零后，未知主题键仍应保留。
        var reset = settings with { ThemeSurfaceSolidity = settings.ThemeSurfaceSolidity.With(AppTheme.Glass, 0) };
        var saved = SettingsCodec.Parse(SettingsCodec.Encode(reset, original));
        var solidityNode = Assert.IsType<JsonObject>(saved["themeSurfaceSolidity"]);
        Assert.False(solidityNode.ContainsKey("glass"));
        Assert.Equal(0.42, solidityNode["futureTheme"]!.GetValue<double>());

        // 如果没有任何未知键且全部归零，则移除整个字段。
        var cleanSaved = SettingsCodec.Parse(SettingsCodec.Encode(reset));
        Assert.False(cleanSaved.ContainsKey("themeSurfaceSolidity"));
    }

    [Fact]
    public void AppSettingsValueEqualityWorksWithSurfaceSolidityAndReset()
    {
        var a = new AppSettings
        {
            Theme = AppTheme.Glass,
            ThemeSurfaceSolidity = ThemeSurfaceSolidityMap.Empty.With(AppTheme.Glass, 0.55).With(AppTheme.Blueprint, 0.25),
        };
        var b = new AppSettings
        {
            Theme = AppTheme.Glass,
            ThemeSurfaceSolidity = ThemeSurfaceSolidityMap.Empty.With(AppTheme.Blueprint, 0.25).With(AppTheme.Glass, 0.55),
        };
        Assert.Equal(a, b);
        Assert.Equal(a.GetHashCode(), b.GetHashCode());

        var reset = a with
        {
            Theme = AppTheme.System,
            ThemeSurfaceSolidity = a.ThemeSurfaceSolidity.With(AppTheme.Glass, 0).With(AppTheme.Blueprint, 0),
        };
        Assert.Equal(new AppSettings(), reset);
        Assert.Equal(ThemeSurfaceSolidityMap.Empty, reset.ThemeSurfaceSolidity);
    }
}
