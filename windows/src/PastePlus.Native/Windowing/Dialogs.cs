using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Windowing;

public static unsafe class Dialogs
{
    /// <summary>系统错误对话框。用于界面还没建立起来时的致命错误（例如数据库打不开）。</summary>
    public static void ShowError(string message)
    {
        fixed (char* text = message)
        fixed (char* title = "PastePlus")
        {
            PInvoke.MessageBox(HWND.Null, text, title, MESSAGEBOX_STYLE.MB_OK | MESSAGEBOX_STYLE.MB_ICONERROR);
        }
    }
}
