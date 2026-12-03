using System.Runtime.InteropServices;

namespace PastePlus.Native.Windowing;

/// <summary>带父窗口的系统消息框。安装程序以链接源文件的方式共用本文件，所以不依赖 CsWin32。</summary>
public static partial class MessageBoxes
{
    private const uint OkCancel = 0x1;
    private const uint IconError = 0x10;
    private const uint IconQuestion = 0x20;
    private const uint IconWarning = 0x30;
    private const uint IconInformation = 0x40;
    private const int IdOk = 1;

    public static bool Confirm(nint owner, string title, string message) =>
        MessageBoxW(owner, message, title, OkCancel | IconQuestion) == IdOk;

    public static void Warn(nint owner, string title, string message) => MessageBoxW(owner, message, title, IconWarning);

    public static void Error(nint owner, string title, string message) => MessageBoxW(owner, message, title, IconError);

    public static void Info(nint owner, string title, string message) => MessageBoxW(owner, message, title, IconInformation);

    [LibraryImport("user32.dll", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int MessageBoxW(nint owner, string text, string caption, uint type);
}
