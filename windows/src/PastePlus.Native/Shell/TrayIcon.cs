using System.Runtime.InteropServices;
using PastePlus.Native.Windowing;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Shell;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Shell;

public sealed record TrayMenuItem(int Id, string Text, bool Checked = false)
{
    public static readonly TrayMenuItem Separator = new(0, "");
}

/// <summary>任务栏通知区域图标（Shell_NotifyIcon）与右键菜单。</summary>
public sealed unsafe class TrayIcon : IDisposable
{
    private const uint IconId = 1;
    private const uint CallbackMessage = PInvoke.WM_APP + 1;

    private readonly MessageWindow _window;
    private HICON _icon;
    private readonly string _tooltip;
    // 资源管理器重启后会广播这个消息，需要重新添加图标。
    private readonly uint _taskbarCreated = PInvoke.RegisterWindowMessage("TaskbarCreated");
    private bool _disposed;

    public TrayIcon(MessageWindow window, string iconPath, string tooltip)
    {
        _window = window;
        _tooltip = tooltip;
        fixed (char* path = iconPath)
        {
            _icon = (HICON)PInvoke.LoadImage(HINSTANCE.Null, path, GDI_IMAGE_TYPE.IMAGE_ICON, 0, 0,
                IMAGE_FLAGS.LR_LOADFROMFILE | IMAGE_FLAGS.LR_DEFAULTSIZE).Value;
        }
        _window.Message += OnMessage;
        Add();
    }

    /// <summary>左键单击图标。</summary>
    public event EventHandler? Clicked;

    /// <summary>右键单击图标，订阅者调用 <see cref="ShowMenu"/> 弹出菜单。</summary>
    public event EventHandler? MenuRequested;

    /// <summary>在鼠标位置弹出菜单，返回用户选中的项目 Id；取消时返回 null。</summary>
    public int? ShowMenu(IReadOnlyList<TrayMenuItem> items)
    {
        var menu = PInvoke.CreatePopupMenu();
        if (menu.IsNull) return null;
        try
        {
            foreach (var item in items)
            {
                if (ReferenceEquals(item, TrayMenuItem.Separator))
                {
                    PInvoke.AppendMenu(menu, MENU_ITEM_FLAGS.MF_SEPARATOR, 0, default(PCWSTR));
                    continue;
                }
                var flags = MENU_ITEM_FLAGS.MF_STRING | (item.Checked ? MENU_ITEM_FLAGS.MF_CHECKED : 0);
                fixed (char* text = item.Text)
                {
                    PInvoke.AppendMenu(menu, flags, (nuint)item.Id, text);
                }
            }

            PInvoke.GetCursorPos(out var point);
            // 弹出前必须把隐藏窗口设为前台，否则点击菜单外部时菜单不会自动关闭。
            PInvoke.SetForegroundWindow(_window.Hwnd);
            var selected = PInvoke.TrackPopupMenuEx(menu,
                (uint)(TRACK_POPUP_MENU_FLAGS.TPM_RETURNCMD | TRACK_POPUP_MENU_FLAGS.TPM_RIGHTBUTTON | TRACK_POPUP_MENU_FLAGS.TPM_NONOTIFY),
                point.X, point.Y, _window.Hwnd, null);
            PInvoke.PostMessage(_window.Hwnd, 0, default, default); // WM_NULL，官方文档要求的收尾
            return selected.Value == 0 ? null : selected.Value;
        }
        finally
        {
            PInvoke.DestroyMenu(menu);
        }
    }

    /// <summary>弹出系统通知（Windows 10/11 上显示为通知中心的消息）。</summary>
    public void ShowNotification(string title, string text)
    {
        var data = CreateData();
        data.uFlags = NOTIFY_ICON_DATA_FLAGS.NIF_INFO;
        data.dwInfoFlags = NOTIFY_ICON_INFOTIP_FLAGS.NIIF_INFO;
        title.AsSpan(0, Math.Min(title.Length, data.szInfoTitle.Length - 1)).CopyTo(data.szInfoTitle.AsSpan());
        text.AsSpan(0, Math.Min(text.Length, data.szInfo.Length - 1)).CopyTo(data.szInfo.AsSpan());
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_MODIFY, in data);
    }

    private bool OnMessage(uint message, nuint wParam, nint lParam)
    {
        if (_taskbarCreated != 0 && message == _taskbarCreated)
        {
            Add();
            return false;
        }
        if (message != CallbackMessage) return false;

        // NOTIFYICON_VERSION_4：lParam 的低 16 位是具体事件。
        switch ((uint)(lParam & 0xFFFF))
        {
            case PInvoke.NIN_SELECT:
                Clicked?.Invoke(this, EventArgs.Empty);
                break;
            case PInvoke.WM_CONTEXTMENU:
                MenuRequested?.Invoke(this, EventArgs.Empty);
                break;
        }
        return true;
    }

    private void Add()
    {
        var data = CreateData();
        data.uFlags = NOTIFY_ICON_DATA_FLAGS.NIF_MESSAGE | NOTIFY_ICON_DATA_FLAGS.NIF_TIP | NOTIFY_ICON_DATA_FLAGS.NIF_SHOWTIP;
        if (!_icon.IsNull)
        {
            data.uFlags |= NOTIFY_ICON_DATA_FLAGS.NIF_ICON;
            data.hIcon = _icon;
        }
        data.uCallbackMessage = CallbackMessage;
        _tooltip.AsSpan(0, Math.Min(_tooltip.Length, data.szTip.Length - 1)).CopyTo(data.szTip.AsSpan());
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_ADD, in data);

        data.uVersion = PInvoke.NOTIFYICON_VERSION_4;
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_SETVERSION, in data);
    }

    private NOTIFYICONDATAW CreateData() => new()
    {
        cbSize = (uint)Marshal.SizeOf<NOTIFYICONDATAW>(),
        hWnd = _window.Hwnd,
        uID = IconId,
    };

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        var data = CreateData();
        PInvoke.Shell_NotifyIcon(NOTIFY_ICON_MESSAGE.NIM_DELETE, in data);
        if (!_icon.IsNull)
        {
            PInvoke.DestroyIcon(_icon);
            _icon = default;
        }
        _window.Message -= OnMessage;
    }
}
