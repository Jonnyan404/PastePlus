using System.Diagnostics;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;

namespace PastePlus.Native.Capture;

/// <summary>一次元素识别：坐标都是屏幕物理像素；<see cref="HitWindow"/> 是指针下最深的子窗口（没有就是顶层窗口）。</summary>
public sealed record CaptureElementRequest(nint TopWindow, nint HitWindow, uint ProcessId, CaptureRegion WindowBounds, int X, int Y);

/// <summary>一次元素识别的完整候选链与默认首选结果。</summary>
public sealed record CaptureElementDetection(IReadOnlyList<CaptureElementCandidate> Candidates, CaptureRegion? Preferred)
{
    public static CaptureElementDetection Empty { get; } = new([], null);
}

/// <summary>
/// 用 MSAA 找指针下的界面元素（对应 mac 的 ScreenshotUIElementDetector）。
/// 不用 UIA 的 ElementFromPoint：它先按坐标找窗口，会命中盖在最上面的截图遮罩；
/// 这里直接对目标窗口取 IAccessible 再 accHitTest，遮罩挡不住。
///
/// 目标程序可能卡住，所以全部跨进程调用都放在专用后台线程上，界面线程只投递请求、异步收结果：
/// 1. 调用前先看窗口是否已无响应；
/// 2. 单次识别超过 <see cref="CancelAfter"/> 就用 CoCancelCall 取消正在等的 COM 调用；
/// 3. 仍卡超过 <see cref="AbandonAfter"/> 就丢下这条线程另起一条，并在一段时间内跳过这个进程；
///    丢弃次数到上限后本次运行不再识别，只吸附窗口和子窗口。
/// </summary>
public sealed unsafe partial class CaptureElementDetector
{
    public static CaptureElementDetector Shared { get; } = new();

    private static readonly TimeSpan CancelAfter = TimeSpan.FromMilliseconds(300);
    private static readonly TimeSpan AbandonAfter = TimeSpan.FromMilliseconds(1500);
    private const int MaximumAbandoned = 3;
    private const long SkipHungMilliseconds = 60_000;
    private const long SkipUnresponsiveMilliseconds = 5_000;

    private readonly object _gate = new();
    private readonly Dictionary<uint, long> _skipUntil = [];
    private Worker? _worker;
    private int _abandoned;

    /// <summary>新请求会顶掉还没开始的旧请求（旧请求得到空结果）；从不抛异常，失败一律返回空结果。</summary>
    public Task<CaptureElementDetection> DetectCandidatesAsync(CaptureElementRequest request)
    {
        lock (_gate)
        {
            var now = Environment.TickCount64;
            if (_worker is { Dead: true }) _worker = null;
            if (_worker is { } busy && busy.BusyFor(now) > AbandonAfter)
            {
                _skipUntil[busy.ProcessId] = now + SkipHungMilliseconds;
                busy.Abandon();
                _worker = null;
                _abandoned++;
                Log.Warn($"截图元素识别：进程 {busy.ProcessId} 无响应，已放弃该线程（第 {_abandoned} 次）");
            }
            if (_abandoned >= MaximumAbandoned) return Task.FromResult(CaptureElementDetection.Empty);
            if (_skipUntil.TryGetValue(request.ProcessId, out var until) && now < until) return Task.FromResult(CaptureElementDetection.Empty);
            try
            {
                _worker ??= new Worker(this);
                return _worker.Enqueue(request);
            }
            catch (Exception error)
            {
                // 起不了线程就当没有元素，退回窗口吸附。
                Log.Error("截图元素识别线程启动失败", error);
                _abandoned = MaximumAbandoned;
                return Task.FromResult(CaptureElementDetection.Empty);
            }
        }
    }

    /// <summary>新请求会顶掉还没开始的旧请求（旧请求得到 null）；从不抛异常，失败一律返回 null。</summary>
    public Task<CaptureRegion?> DetectAsync(CaptureElementRequest request) =>
        DetectCandidatesAsync(request).ContinueWith(
            static task => task.IsCompletedSuccessfully ? task.Result.Preferred : null,
            TaskScheduler.Default);

    private void Skip(uint process, long milliseconds)
    {
        lock (_gate) _skipUntil[process] = Environment.TickCount64 + milliseconds;
    }

    private sealed class Worker
    {
        private readonly CaptureElementDetector _owner;
        private readonly AutoResetEvent _signal = new(false);
        private readonly Timer _watchdog;
        private (CaptureElementRequest Request, TaskCompletionSource<CaptureElementDetection> Result)? _pending;
        private TaskCompletionSource<CaptureElementDetection>? _running;
        private long _busySince;
        private volatile uint _threadId;
        private volatile bool _abandoned;
        private bool _watchdogDisposed;
        private bool _exited;

        public uint ProcessId { get; private set; }
        /// <summary>线程意外退出；下次请求时换一条新线程。</summary>
        public bool Dead { get; private set; }

        public Worker(CaptureElementDetector owner)
        {
            _owner = owner;
            _watchdog = new Timer(_ => CancelIfSlow(), null, Timeout.Infinite, Timeout.Infinite);
            var thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 截图元素识别" };
            thread.SetApartmentState(ApartmentState.MTA);
            thread.Start();
        }

        public TimeSpan BusyFor(long now)
        {
            var since = Volatile.Read(ref _busySince);
            return since == 0 ? TimeSpan.Zero : TimeSpan.FromMilliseconds(now - since);
        }

        /// <summary>在 owner 的锁内调用。</summary>
        public Task<CaptureElementDetection> Enqueue(CaptureElementRequest request)
        {
            _pending?.Result.TrySetResult(CaptureElementDetection.Empty);
            var result = new TaskCompletionSource<CaptureElementDetection>(TaskCreationOptions.RunContinuationsAsynchronously);
            if (_abandoned || Dead || _exited)
            {
                result.TrySetResult(CaptureElementDetection.Empty);
                return result.Task;
            }
            _pending = (request, result);
            _signal.Set();
            return result.Task;
        }

        /// <summary>在 owner 的锁内调用。线程本身还卡在调用里，回来后看到标记就退出。</summary>
        public void Abandon()
        {
            _abandoned = true;
            if (!_watchdogDisposed)
            {
                _watchdogDisposed = true;
                _watchdog.Dispose();
            }
            _pending?.Result.TrySetResult(CaptureElementDetection.Empty);
            _pending = null;
            // 正在跑的那次也立刻给空结果，界面那边的 await 不会一直挂着引用截图窗口。
            _running?.TrySetResult(CaptureElementDetection.Empty);
            if (!_exited) _signal.Set();
        }

        private void CancelIfSlow()
        {
            try
            {
                lock (_owner._gate)
                {
                    if (!_abandoned && _threadId != 0 && BusyFor(Environment.TickCount64) > CancelAfter)
                        _ = CoCancelCall(_threadId, 0);
                }
            }
            catch (Exception error) { Log.Error("截图元素识别取消调用失败", error); }
        }

        private void Run()
        {
            try { Loop(); }
            catch (Exception error)
            {
                // 后台线程上的未处理异常会结束整个进程，这里兜住，只让这条线程退出。
                Log.Error("截图元素识别线程退出", error);
                lock (_owner._gate)
                {
                    Dead = true;
                    _pending?.Result.TrySetResult(CaptureElementDetection.Empty);
                    _pending = null;
                    _running?.TrySetResult(CaptureElementDetection.Empty);
                    _running = null;
                }
            }
        }

        private void Loop()
        {
            var comInitialized = false;
            var callCancellationEnabled = false;
            try
            {
                comInitialized = CoInitializeEx(0, 0) >= 0; // COINIT_MULTITHREADED
                if (comInitialized) callCancellationEnabled = CoEnableCallCancellation(0) >= 0;
                lock (_owner._gate) _threadId = GetCurrentThreadId();
            }
            catch (Exception error) { Log.Error("截图元素识别线程初始化失败", error); }
            try
            {
                while (true)
                {
                    _signal.WaitOne();
                    CaptureElementRequest request;
                    TaskCompletionSource<CaptureElementDetection> result;
                    lock (_owner._gate)
                    {
                        if (_abandoned) return;
                        if (_pending is not { } pending) continue;
                        _pending = null;
                        (request, result) = pending;
                        ProcessId = request.ProcessId;
                        _running = result;
                        Volatile.Write(ref _busySince, Environment.TickCount64);
                        if (!_watchdogDisposed) _watchdog.Change(CancelAfter, TimeSpan.FromMilliseconds(100));
                    }
                    var detection = CaptureElementDetection.Empty;
                    try { detection = Detect(request); }
                    catch (Exception error) { Log.Error("截图元素识别失败", error); }
                    lock (_owner._gate)
                    {
                        Volatile.Write(ref _busySince, 0);
                        _running = null;
                        if (!_abandoned && !_watchdogDisposed) _watchdog.Change(Timeout.Infinite, Timeout.Infinite);
                    }
                    result.TrySetResult(_abandoned ? CaptureElementDetection.Empty : detection);
                    if (_abandoned) return;
                }
            }
            finally
            {
                lock (_owner._gate)
                {
                    _exited = true;
                    _threadId = 0;
                    Volatile.Write(ref _busySince, 0);
                    if (!_watchdogDisposed)
                    {
                        _watchdogDisposed = true;
                        _watchdog.Dispose();
                    }
                    _signal.Dispose();
                }
                if (callCancellationEnabled) _ = CoDisableCallCancellation(0);
                if (comInitialized) CoUninitialize();
            }
        }

        private CaptureElementDetection Detect(CaptureElementRequest request)
        {
            var started = Stopwatch.GetTimestamp();
            bool HasBudget() => Stopwatch.GetElapsedTime(started) < CaptureElementPolicy.Budget;

            // 无响应的窗口不碰：AccessibleObjectFromWindow 会给它发 WM_GETOBJECT。
            if (IsHungAppWindow(request.TopWindow) || SendMessageTimeoutW(request.HitWindow, 0, 0, 0, 0x0003, 100, out _) == 0)
            {
                _owner.Skip(request.ProcessId, SkipUnresponsiveMilliseconds);
                return CaptureElementDetection.Empty;
            }

            var owned = new List<nint>();
            try
            {
                var iid = AccessibleId;
                if (AccessibleObjectFromWindow(request.HitWindow, 0xFFFFFFFC, &iid, out var root) < 0 || root == 0) return CaptureElementDetection.Empty; // OBJID_CLIENT
                owned.Add(root);

                // 一层层 accHitTest 到最深的元素；返回简单子元素（VT_I4）时停在它的父对象上。
                var element = root;
                var child = 0;
                for (var depth = 0; depth < CaptureElementPolicy.MaximumHitDepth && HasBudget(); depth++)
                {
                    Variant hit = default;
                    if (HitTest(element, request.X, request.Y, &hit) < 0) break;
                    if (hit.Type == VtDispatch && hit.Pointer != 0)
                    {
                        var next = QueryAccessible(hit.Pointer);
                        _ = VariantClear(&hit);
                        if (next == 0) break;
                        if (next == element) { Release(next); break; }
                        owned.Add(next);
                        element = next;
                        continue;
                    }
                    if (hit.Type == VtI4) child = hit.Int;
                    _ = VariantClear(&hit);
                    break;
                }

                // 从最深处往上收集候选（与 mac 的 collectAncestors 相同），整窗大小的祖先以上都不用再看。
                var candidates = new List<CaptureElementCandidate>();
                for (var level = 0; level < CaptureElementPolicy.MaximumParentDepth && HasBudget(); level++)
                {
                    if (Location(element, child) is { } bounds)
                    {
                        if (CaptureElementPolicy.IsWindowSized(CaptureElementPolicy.Intersect(bounds, request.WindowBounds) ?? bounds, request.WindowBounds)) break;
                        var kind = Role(element, child);
                        if (kind != CaptureElementKind.Ignored && CaptureElementPolicy.Usable(bounds, request.X, request.Y, request.WindowBounds) is { } usable)
                            candidates.Add(new CaptureElementCandidate(usable, kind));
                    }
                    if (child != 0) { child = 0; continue; }
                    var parent = Parent(element);
                    if (parent == 0) break;
                    if (parent == element) { Release(parent); break; }
                    owned.Add(parent);
                    element = parent;
                }
                return new CaptureElementDetection(candidates, CaptureElementPolicy.PickBest(candidates));
            }
            finally
            {
                foreach (var pointer in owned) Release(pointer);
            }
        }
    }

    // ---- IAccessible 的 vtable 调用（IUnknown 3 个 + IDispatch 4 个之后的顺序见 oleacc.idl） ----

    private static readonly Guid AccessibleId = new("618736E0-3C3D-11CF-810C-00AA00389B71");
    private const ushort VtI4 = 3;
    private const ushort VtBstr = 8;
    private const ushort VtDispatch = 9;

    /// <summary>64 位下的 VARIANT 是 24 字节（联合体里最大的 BRECORD 是两个指针）；按值传参时大小必须对。</summary>
    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct Variant
    {
        [FieldOffset(0)] public ushort Type;
        [FieldOffset(8)] public int Int;
        [FieldOffset(8)] public nint Pointer;
    }

    private static nint* Table(nint instance) => *(nint**)instance;

    private static void Release(nint instance) => ((delegate* unmanaged<nint, uint>)Table(instance)[2])(instance);

    private static nint QueryAccessible(nint instance)
    {
        var iid = AccessibleId;
        nint result = 0;
        return ((delegate* unmanaged<nint, Guid*, nint*, int>)Table(instance)[0])(instance, &iid, &result) >= 0 ? result : 0;
    }

    private static nint Parent(nint accessible)
    {
        nint dispatch = 0;
        if (((delegate* unmanaged<nint, nint*, int>)Table(accessible)[7])(accessible, &dispatch) < 0 || dispatch == 0) return 0;
        var parent = QueryAccessible(dispatch);
        Release(dispatch);
        return parent;
    }

    private static CaptureElementKind Role(nint accessible, int child)
    {
        Variant role = default;
        var target = new Variant { Type = VtI4, Int = child };
        if (((delegate* unmanaged<nint, Variant, Variant*, int>)Table(accessible)[13])(accessible, target, &role) < 0) return CaptureElementKind.Other;
        // Chromium 对没有 MSAA 对应的角色返回标签名字符串（如 div），按容器处理。
        var kind = role.Type switch
        {
            VtI4 => CaptureElementPolicy.KindForMsaaRole(role.Int),
            VtBstr => CaptureElementKind.Container,
            _ => CaptureElementKind.Other,
        };
        _ = VariantClear(&role);
        return kind;
    }

    private static CaptureRegion? Location(nint accessible, int child)
    {
        int left = 0, top = 0, width = 0, height = 0;
        var target = new Variant { Type = VtI4, Int = child };
        if (((delegate* unmanaged<nint, int*, int*, int*, int*, Variant, int>)Table(accessible)[22])(accessible, &left, &top, &width, &height, target) < 0) return null;
        return width > 0 && height > 0 ? new CaptureRegion(left, top, width, height) : null;
    }

    private static int HitTest(nint accessible, int x, int y, Variant* result) =>
        ((delegate* unmanaged<nint, int, int, Variant*, int>)Table(accessible)[24])(accessible, x, y, result);

    [LibraryImport("oleacc.dll")] private static partial int AccessibleObjectFromWindow(nint window, uint objectId, Guid* iid, out nint result);
    [LibraryImport("oleaut32.dll")] private static partial int VariantClear(Variant* variant);
    [LibraryImport("ole32.dll")] private static partial int CoInitializeEx(nint reserved, uint flags);
    [LibraryImport("ole32.dll")] private static partial void CoUninitialize();
    [LibraryImport("ole32.dll")] private static partial int CoEnableCallCancellation(nint reserved);
    [LibraryImport("ole32.dll")] private static partial int CoDisableCallCancellation(nint reserved);
    [LibraryImport("ole32.dll")] private static partial int CoCancelCall(uint threadId, uint timeout);
    [LibraryImport("kernel32.dll")] private static partial uint GetCurrentThreadId();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsHungAppWindow(nint window);
    [LibraryImport("user32.dll")] private static partial nint SendMessageTimeoutW(nint window, uint message, nint wParam, nint lParam, uint flags, uint timeout, out nint result);
}
