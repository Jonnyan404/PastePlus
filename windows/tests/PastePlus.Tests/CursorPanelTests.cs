using System.Text;
using PastePlus.Core.Presentation;
using PastePlus.Core.Settings;

namespace PastePlus.Tests;

/// <summary>对齐 mac 的 cursorPanelAnchorFlipsToFitAroundPointer 与「跟随光标」设置持久化。</summary>
public class CursorPanelTests
{
    [Fact]
    public void AnchorFlipsToFitAroundPointer()
    {
        // 屏幕 1000×800，面板 320×440。
        Assert.Equal((108, 108, 320, 440), CursorPanelAnchor.Frame(100, 100, 320, 440, 0, 0, 1000, 800));
        // 右边放不下：翻到左侧。
        Assert.Equal((572, 108, 320, 440), CursorPanelAnchor.Frame(900, 100, 320, 440, 0, 0, 1000, 800));
        // 下边放不下：翻到上方。
        Assert.Equal((108, 252, 320, 440), CursorPanelAnchor.Frame(100, 700, 320, 440, 0, 0, 1000, 800));
        // 上下都放不下：以指针为中心再夹回屏幕。
        Assert.Equal((108, 0, 320, 440), CursorPanelAnchor.Frame(100, 200, 320, 440, 0, 0, 1000, 500));
        // 第二块屏幕的偏移和 200% 缩放下的间距。
        Assert.Equal((1116, 116, 640, 880), CursorPanelAnchor.Frame(1100, 100, 640, 880, 1000, 0, 2000, 1600, scale: 2));
    }

    [Fact]
    public void CursorStyleRoundTrips()
    {
        var encoded = SettingsCodec.Encode(new AppSettings { HistoryPanelStyle = HistoryPanelStyle.Cursor });
        Assert.Contains("\"historyPanelStyle\":\"cursor\"", Encoding.UTF8.GetString(encoded));
        Assert.Equal(HistoryPanelStyle.Cursor, SettingsCodec.Decode(SettingsCodec.Parse(encoded)).HistoryPanelStyle);
    }
}
