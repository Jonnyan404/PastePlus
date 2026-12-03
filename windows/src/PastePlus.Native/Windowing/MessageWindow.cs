using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Windowing;

/// <summary>
/// 一个永不显示的隐藏窗口，用来接收剪贴板、热键、托盘图标的系统消息。
/// 必须在 UI 线程上创建：消息由该线程的消息循环分发。
/// </summary>
/// <remarks>
/// 不用 HWND_MESSAGE（纯消息窗口），因为它收不到资源管理器重启时广播的 TaskbarCreated，托盘图标会丢失。
/// </remarks>
public sealed unsafe class MessageWindow : IDisposable
{
    private const string ClassName = "PastePlus.MessageWindow";
    // 窗口过程是从原生代码回调的静态函数，用线程安全字典找回对应的实例。
    private static readonly ConcurrentDictionary<nint, MessageWindow> Instances = [];
    private static readonly Lock ClassGate = new();
    private static bool _classRegistered;
    private int _disposed;

    public MessageWindow()
    {
        var instance = (HINSTANCE)(void*)PInvoke.GetModuleHandle(default(PCWSTR));
        RegisterClassOnce(instance);
        fixed (char* className = ClassName)
        {
            Hwnd = PInvoke.CreateWindowEx(
                WINDOW_EX_STYLE.WS_EX_TOOLWINDOW, className, className, WINDOW_STYLE.WS_POPUP,
                0, 0, 0, 0, HWND.Null, HMENU.Null, instance, null);
        }
        if (Hwnd.IsNull) throw new InvalidOperationException($"创建消息窗口失败：{Marshal.GetLastPInvokeError()}");
        Instances[Handle] = this;
    }

    public nint Handle => (nint)Hwnd.Value;

    internal HWND Hwnd { get; }

    /// <summary>
    /// 收到消息时依次调用订阅者；任一订阅者返回 true 表示已处理。
    /// 参数：消息号、wParam、lParam。
    /// </summary>
    public event Func<uint, nuint, nint, bool>? Message;

    private static void RegisterClassOnce(HINSTANCE instance)
    {
        lock (ClassGate)
        {
            if (_classRegistered) return;
            fixed (char* className = ClassName)
            {
                var windowClass = new WNDCLASSEXW
                {
                    cbSize = (uint)sizeof(WNDCLASSEXW),
                    lpfnWndProc = &WindowProc,
                    hInstance = instance,
                    lpszClassName = className,
                };
                if (PInvoke.RegisterClassEx(in windowClass) == 0)
                {
                    throw new InvalidOperationException($"注册窗口类失败：{Marshal.GetLastPInvokeError()}");
                }
            }
            _classRegistered = true;
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static LRESULT WindowProc(HWND hwnd, uint message, WPARAM wParam, LPARAM lParam)
    {
        try
        {
            if (Instances.TryGetValue((nint)hwnd.Value, out var window) && window.Message is { } handlers)
            {
                foreach (var handler in Delegate.EnumerateInvocationList(handlers))
                {
                    try
                    {
                        if (handler(message, wParam.Value, lParam.Value)) return new LRESULT(0);
                    }
                    catch (Exception error)
                    {
                        // 异常不能穿过原生回调边界，否则进程会直接崩溃。
                        Log.Error($"处理窗口消息 0x{message:X} 失败", error);
                    }
                }
            }
        }
        catch (Exception error)
        {
            Log.Error($"分发窗口消息 0x{message:X} 失败", error);
        }
        return PInvoke.DefWindowProc(hwnd, message, wParam, lParam);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        Instances.TryRemove(Handle, out _);
        if (!Hwnd.IsNull) PInvoke.DestroyWindow(Hwnd);
    }
}
