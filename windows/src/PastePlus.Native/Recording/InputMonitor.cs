using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using PastePlus.Core.Recording;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.UI.WindowsAndMessaging;

namespace PastePlus.Native.Recording;

/// <summary>
/// 录制期间的全局鼠标 / 键盘记录（低级钩子），用于点击波纹、按键提示和自动运镜。
/// </summary>
/// <remarks>
/// <para>钩子装在一条专用线程上，回调只做记录、立刻返回：界面线程再忙也不会拖慢系统输入（低级钩子回调慢了，全系统的鼠标键盘都会卡）。</para>
/// <para>不记录输入的文字：没有修饰键的字母数字只记“按过键”的时间（给自动运镜判断正在打字），不记是哪个键。只在录制期间安装，结束即卸载。</para>
/// </remarks>
public sealed unsafe class InputMonitor : IDisposable
{
    private const int MaxEvents = 20_000;
    private const int ErrorInvalidThreadId = 1444;
    private static volatile InputMonitor? _current;

    private readonly CaptureRegion _region;
    private readonly double _scale;
    private readonly Func<double> _clock;
    private readonly bool _clicks;
    private readonly bool _keys;
    private readonly RecordingOverlayState _overlays;
    private readonly Lock _gate = new();
    private readonly List<RecordingInputEvent> _events = [];
    private readonly HashSet<uint> _held = [];
    private readonly Thread _thread;
    private readonly ManualResetEventSlim _ready = new();
    private uint _threadId;
    private volatile bool _stopping;
    private int _disposed;
    private int _hookErrorLogged;
    private bool _control, _alt, _shift, _windows;

    /// <param name="region">录制区域（物理像素）。</param>
    /// <param name="scale">区域所在屏幕的缩放比例：叠加层按逻辑像素画，大小与 mac 一致。</param>
    /// <param name="clock">录屏时钟（秒）。</param>
    public InputMonitor(CaptureRegion region, double scale, Func<double> clock, bool clicks, bool keys, RecordingOverlayState overlays)
    {
        _region = region;
        _scale = Math.Max(scale, 0.5);
        _clock = clock;
        _clicks = clicks;
        _keys = keys;
        _overlays = overlays;
        _control = Down(0x11);
        _alt = Down(0x12);
        _shift = Down(0x10);
        _windows = Down(0x5B) || Down(0x5C);
        _thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 录屏输入", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
        _ready.Wait(TimeSpan.FromSeconds(2));
    }

    /// <summary>录制期间的输入记录（时间与录屏同一时钟，坐标按选区归一化）。</summary>
    public List<RecordingInputEvent> Events()
    {
        lock (_gate) return [.. _events];
    }

    private void Run()
    {
        Volatile.Write(ref _threadId, PInvoke.GetCurrentThreadId());
        // 强制系统为本线程建立消息队列，避免 _ready.Set() 后立刻 PostThreadMessage 碰到 ERROR_INVALID_THREAD_ID。
        MSG queueInit;
        PInvoke.PeekMessage(&queueInit, HWND.Null, 0, 0, PEEK_MESSAGE_REMOVE_TYPE.PM_NOREMOVE);
        _current = this;
        var mouse = PInvoke.SetWindowsHookEx(WINDOWS_HOOK_ID.WH_MOUSE_LL, &OnMouse, default(HINSTANCE), 0);
        var keyboard = PInvoke.SetWindowsHookEx(WINDOWS_HOOK_ID.WH_KEYBOARD_LL, &OnKeyboard, default(HINSTANCE), 0);
        if (mouse.IsNull || keyboard.IsNull) Log.Warn($"录屏输入钩子安装失败：{Marshal.GetLastPInvokeError()}");
        _ready.Set();
        try
        {
            if (!_stopping)
            {
                MSG message;
                while (!_stopping && PInvoke.GetMessage(&message, HWND.Null, 0, 0).Value > 0) { }
            }
        }
        finally
        {
            if (!mouse.IsNull) PInvoke.UnhookWindowsHookEx(mouse);
            if (!keyboard.IsNull) PInvoke.UnhookWindowsHookEx(keyboard);
            if (ReferenceEquals(_current, this)) _current = null;
            Volatile.Write(ref _threadId, 0);
        }
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static LRESULT OnMouse(int code, WPARAM message, LPARAM data)
    {
        if (code >= 0 && data.Value != 0 && _current is { } monitor)
        {
            try { monitor.HandleMouse((uint)message.Value, (MSLLHOOKSTRUCT*)data.Value); }
            catch (Exception error) { ReportHookError(monitor, "录屏鼠标记录失败", error); }
        }
        return PInvoke.CallNextHookEx(default, code, message, data);
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static LRESULT OnKeyboard(int code, WPARAM message, LPARAM data)
    {
        if (code >= 0 && data.Value != 0 && _current is { } monitor)
        {
            try { monitor.HandleKey((uint)message.Value, (KBDLLHOOKSTRUCT*)data.Value); }
            catch (Exception error) { ReportHookError(monitor, "录屏按键记录失败", error); }
        }
        return PInvoke.CallNextHookEx(default, code, message, data);
    }

    private static void ReportHookError(InputMonitor monitor, string message, Exception error)
    {
        if (Interlocked.Exchange(ref monitor._hookErrorLogged, 1) == 0)
            ThreadPool.QueueUserWorkItem(static state => Log.Error(state.Message, state.Error), (Message: message, Error: error), preferLocal: false);
    }

    private void HandleMouse(uint message, MSLLHOOKSTRUCT* info)
    {
        RecordingInputKind kind;
        RecordingMouseButton? button = null;
        switch (message)
        {
            case 0x0201: kind = RecordingInputKind.MouseDown; button = RecordingMouseButton.Left; break;
            case 0x0202: kind = RecordingInputKind.MouseUp; button = RecordingMouseButton.Left; break;
            case 0x0204: kind = RecordingInputKind.MouseDown; button = RecordingMouseButton.Right; break;
            case 0x0205: kind = RecordingInputKind.MouseUp; button = RecordingMouseButton.Right; break;
            case 0x020A or 0x020E: kind = RecordingInputKind.Scroll; break;
            default: return;
        }
        var time = _clock();
        var x = (info->pt.X - _region.X) / (double)_region.Width;
        var y = (info->pt.Y - _region.Y) / (double)_region.Height;
        Add(new RecordingInputEvent(time, kind, x, y, button));
        if (_clicks && kind == RecordingInputKind.MouseDown && x is >= 0 and <= 1 && y is >= 0 and <= 1)
        {
            _overlays.AddClick(new((info->pt.X - _region.X) / _scale, (info->pt.Y - _region.Y) / _scale, button!.Value, time));
        }
    }

    private void HandleKey(uint message, KBDLLHOOKSTRUCT* info)
    {
        var down = message is 0x0100 or 0x0104; // WM_KEYDOWN / WM_SYSKEYDOWN
        var up = message is 0x0101 or 0x0105;
        if (!down && !up) return;
        var key = info->vkCode;
        switch (key)
        {
            case 0x10 or 0xA0 or 0xA1: _shift = down; break;
            case 0x11 or 0xA2 or 0xA3: _control = down; break;
            case 0x12 or 0xA4 or 0xA5: _alt = down; break;
            case 0x5B or 0x5C: _windows = down; break;
        }
        if (up)
        {
            _held.Remove(key);
            return;
        }
        var repeat = !_held.Add(key);
        var time = _clock();
        var (cursorX, cursorY) = Windowing.WindowHelper.CursorPosition();
        Add(new RecordingInputEvent(time, RecordingInputKind.KeyDown, (cursorX - _region.X) / (double)_region.Width, (cursorY - _region.Y) / (double)_region.Height));
        var meaningful = RecordingKeyHud.HasMeaningfulModifier(_control, _alt, _windows);
        if (_keys && !repeat && RecordingKeyHud.ShouldDisplay((int)key, meaningful))
        {
            _overlays.AddKey(RecordingKeyHud.Label((int)key, _control, _alt, _shift, _windows), time);
        }
    }

    private void Add(RecordingInputEvent item)
    {
        lock (_gate)
        {
            if (_events.Count < MaxEvents) _events.Add(item);
        }
    }

    private static bool Down(int key) => (PInvoke.GetAsyncKeyState(key) & 0x8000) != 0;

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        _stopping = true;
        var threadId = Volatile.Read(ref _threadId);
        if (threadId != 0)
        {
            for (var attempt = 0; attempt < 5; attempt++)
            {
                if (PInvoke.PostThreadMessage(threadId, PInvoke.WM_QUIT, 0, 0)) break;
                if (Marshal.GetLastPInvokeError() != ErrorInvalidThreadId) break;
                Thread.Sleep(5);
            }
        }
        if (_thread.IsAlive && Thread.CurrentThread != _thread) _thread.Join(TimeSpan.FromSeconds(2));
        if (!_thread.IsAlive) Volatile.Write(ref _threadId, 0);
        // _ready 不释放：钩子线程启动得慢时可能晚于这里才去 Set 它。
    }
}
