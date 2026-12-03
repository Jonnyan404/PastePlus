using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using PastePlus.Core.Settings;
using Windows.System;
using Windows.UI.Core;

namespace PastePlus.App.Views;

/// <summary>
/// 快捷键录制框：获得焦点后直接按下组合键即可。Backspace 清除，Esc 放弃修改。
/// 全局快捷键至少要包含 Ctrl / Alt / Shift 中的一个（F1–F24 可以单独用，mac 同样），避免抢占普通按键；
/// 面板内快捷键（<paramref name="plainKeys"/>）只在面板里生效，可以是单独的键，例如截图区域的 , 和 .。
/// </summary>
internal sealed class HotKeyBox
{
    private readonly bool _plainKeys;
    private HotKey _value;

    public HotKeyBox(HotKey value, bool plainKeys = false)
    {
        _value = value;
        _plainKeys = plainKeys;
        Element = new TextBox { IsReadOnly = true, Width = 200, Text = value.ToString() };
        Element.GotFocus += (_, _) => Element.Text = L("请按下新的组合键…", "Press new shortcut…");
        Element.LostFocus += (_, _) => Element.Text = _value.ToString();
        Element.PreviewKeyDown += OnKeyDown;
    }

    public TextBox Element { get; }

    /// <summary>用户录入了新的组合键。</summary>
    public event EventHandler<HotKey>? Changed;

    public void SetValue(HotKey value)
    {
        _value = value;
        Element.Text = value.ToString();
    }

    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        e.Handled = true;
        var key = e.Key;
        if (key == VirtualKey.Escape)
        {
            Element.Text = _value.ToString();
            return;
        }
        if (key == VirtualKey.Back)
        {
            Commit(HotKey.Unset);
            return;
        }
        if (key is VirtualKey.Control or VirtualKey.Menu or VirtualKey.Shift or VirtualKey.LeftWindows or VirtualKey.RightWindows)
        {
            return; // 只按了修饰键，继续等待
        }

        uint modifiers = 0;
        if (IsDown(VirtualKey.Control)) modifiers |= HotKey.ModControl;
        if (IsDown(VirtualKey.Menu)) modifiers |= HotKey.ModAlt;
        if (IsDown(VirtualKey.Shift)) modifiers |= HotKey.ModShift;
        if (IsDown(VirtualKey.LeftWindows) || IsDown(VirtualKey.RightWindows)) modifiers |= HotKey.ModWin;
        var functionKey = key is >= VirtualKey.F1 and <= VirtualKey.F24;
        if (modifiers == 0 && !_plainKeys && !functionKey)
        {
            Element.Text = L("需要同时按住 Ctrl、Alt 或 Shift", "Include Ctrl, Alt, or Shift");
            return;
        }
        Commit(new HotKey((uint)key, modifiers));
    }

    private void Commit(HotKey value)
    {
        SetValue(value);
        Changed?.Invoke(this, value);
    }

    private static bool IsDown(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
}
