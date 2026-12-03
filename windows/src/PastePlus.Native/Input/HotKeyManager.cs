using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using Windows.Win32;
using Windows.Win32.UI.Input.KeyboardAndMouse;

namespace PastePlus.Native.Input;

/// <summary>系统全局快捷键（RegisterHotKey）。按下时在 UI 线程触发 <see cref="Pressed"/>。</summary>
public sealed class HotKeyManager : IDisposable
{
    private readonly MessageWindow _window;
    private readonly HashSet<int> _registered = [];

    public HotKeyManager(MessageWindow window)
    {
        _window = window;
        _window.Message += OnMessage;
    }

    /// <summary>参数为注册时传入的 id。</summary>
    public event EventHandler<int>? Pressed;

    /// <summary>注册或替换快捷键。返回 false 表示组合键已被其他程序占用。</summary>
    public bool Register(int id, HotKey hotKey)
    {
        Unregister(id);
        if (!hotKey.IsAssigned) return true;
        // MOD_NOREPEAT：按住不放时不重复触发。
        var modifiers = (HOT_KEY_MODIFIERS)hotKey.Modifiers | HOT_KEY_MODIFIERS.MOD_NOREPEAT;
        if (!PInvoke.RegisterHotKey(_window.Hwnd, id, modifiers, hotKey.KeyCode)) return false;
        _registered.Add(id);
        return true;
    }

    public void Unregister(int id)
    {
        if (_registered.Remove(id)) PInvoke.UnregisterHotKey(_window.Hwnd, id);
    }

    private bool OnMessage(uint message, nuint wParam, nint lParam)
    {
        if (message != PInvoke.WM_HOTKEY) return false;
        Pressed?.Invoke(this, (int)wParam);
        return true;
    }

    public void Dispose()
    {
        foreach (var id in _registered.ToList()) Unregister(id);
        _window.Message -= OnMessage;
    }
}
