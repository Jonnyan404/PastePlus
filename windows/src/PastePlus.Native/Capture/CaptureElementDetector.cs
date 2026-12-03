using System.Diagnostics;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Presentation;
using Windows.Win32.Foundation;
using Windows.Win32.UI.Accessibility;

namespace PastePlus.Native.Capture;

/// <summary>
/// 一次元素识别：坐标都是屏幕物理像素；<see cref="HitWindow"/> 是指针下最深的子窗口（没有就是顶层窗口）。
/// <see cref="Index"/> 是本次截图会话的空间缓存，识别结果会写进去；<see cref="IsPrewarm"/> 的请求只填缓存，
/// 不顶掉悬停请求，也不会被它们取消。
/// </summary>
public sealed record CaptureElementRequest(nint TopWindow, nint HitWindow, uint ProcessId, CaptureRegion WindowBounds, int X, int Y)
{
    public string TopWindowClass { get; init; } = "";
    public CaptureSpatialIndex? Index { get; init; }
    public double Scale { get; init; } = 1.0;
    public bool IsPrewarm { get; init; }
}

/// <summary>一次元素识别的完整候选链（从深到浅）与默认首选结果。</summary>
public sealed record CaptureElementDetection(IReadOnlyList<CaptureElementCandidate> Candidates, CaptureRegion? Preferred)
{
    public static CaptureElementDetection Empty { get; } = new([], null);
}

/// <summary>
/// 找指针下的界面元素（对应 mac 的 ScreenshotUIElementDetector）。
/// 首选 UI Automation：从截图前快照到的目标 HWND 起步（ElementFromHandleBuildCache），绝不调用按坐标找窗口的
/// ElementFromPoint（会命中盖在最上面的截图遮罩）；属性用 CacheRequest 批量取回，一个容器的全部子节点一次往返。
/// 普通窗口在首次进入时做有上限的整树快照写进 <see cref="CaptureSpatialIndex"/>，之后整个会话 0 次跨进程；
/// Chromium / Electron 这类巨型或按需建树的窗口改为沿指针做点导向下降，并把沿途兄弟节点一起缓存。
/// UIA 拿不到树时退回 MSAA（AccessibleObjectFromWindow + accHitTest）。
///
/// 目标程序可能卡住，所以全部跨进程调用都放在几条专用 MTA 后台线程上，按进程分派，卡住的进程拖不住其他进程：
/// 1. UIA 连接 / 事务超时设为 <see cref="UiaTimeoutMilliseconds"/>；每次跨进程调用前检查协作取消；
/// 2. 单次 MSAA 调用超过 <see cref="CancelCallAfter"/> 用 CoCancelCall 取消；
/// 3. 一次识别超过 <see cref="AbandonAfter"/> 就丢下这条线程另起一条，并在一段时间内跳过这个进程；
///    频繁丢弃时暂停新开线程一会儿，下次截图会话再恢复，不会永久失效。
/// </summary>
public sealed unsafe partial class CaptureElementDetector
{
    public static CaptureElementDetector Shared { get; } = new();

    private const int LaneCount = 3;
    private static readonly TimeSpan CancelCallAfter = TimeSpan.FromMilliseconds(150);
    private static readonly TimeSpan AbandonAfter = TimeSpan.FromMilliseconds(1200);
    private static readonly TimeSpan SnapshotBudget = TimeSpan.FromMilliseconds(100);
    private const int SnapshotNodeCap = 1200;
    private const uint UiaTimeoutMilliseconds = 150;
    private const long SkipHungMilliseconds = 60_000;
    private const long SkipUnresponsiveMilliseconds = 5_000;
    private const int MaximumAbandonsInWindow = 6;
    private const long AbandonWindowMilliseconds = 10 * 60_000;
    private const long SpawnCooldownMilliseconds = 60_000;
    private const int WatchdogPeriodMilliseconds = 50;

    private readonly object _gate = new();
    private readonly Dictionary<uint, long> _skipUntil = [];
    private readonly Dictionary<uint, int> _stuckProcesses = [];
    private readonly HashSet<nint> _liveWindows = [];
    private readonly Worker?[] _lanes = new Worker?[LaneCount];
    private readonly Queue<long> _abandonTimes = new();
    private readonly Timer _watchdog;
    private bool _watchdogRunning;
    private long _spawnBlockedUntil;

    private CaptureElementDetector()
    {
        _watchdog = new Timer(_ => Watch(), null, Timeout.Infinite, Timeout.Infinite);
    }

    /// <summary>
    /// 悬停请求：顶掉所有线程上还没开始的旧悬停请求（旧请求得到空结果），并取消正在查其他窗口的旧悬停请求。
    /// 从不抛异常，失败一律返回空结果。
    /// </summary>
    public Task<CaptureElementDetection> DetectCandidatesAsync(CaptureElementRequest request)
    {
        lock (_gate)
        {
            var now = Environment.TickCount64;
            if (_skipUntil.TryGetValue(request.ProcessId, out var until) && now < until) return Task.FromResult(CaptureElementDetection.Empty);
            if (!request.IsPrewarm)
                foreach (var lane in _lanes) lane?.Supersede(request.TopWindow);
            try
            {
                if (PickLane(request.ProcessId, now) is not { } worker) return Task.FromResult(CaptureElementDetection.Empty);
                var task = worker.Enqueue(request);
                if (!_watchdogRunning)
                {
                    _watchdogRunning = true;
                    _watchdog.Change(WatchdogPeriodMilliseconds, WatchdogPeriodMilliseconds);
                }
                return task;
            }
            catch (Exception error)
            {
                // 起不了线程就当没有元素，退回窗口吸附；冷却后再试。
                Log.Error("截图元素识别线程启动失败", error);
                _spawnBlockedUntil = now + SpawnCooldownMilliseconds;
                return Task.FromResult(CaptureElementDetection.Empty);
            }
        }
    }

    /// <summary>新请求会顶掉还没开始的旧请求（旧请求得到 null）；从不抛异常，失败一律返回 null。</summary>
    public Task<CaptureRegion?> DetectAsync(CaptureElementRequest request) =>
        DetectCandidatesAsync(request).ContinueWith(
            static task => task.IsCompletedSuccessfully ? task.Result.Preferred : null,
            TaskScheduler.Default);

    /// <summary>截图开始时预热指针所在窗口：普通窗口做整树快照，按需建树的窗口在指针处做一次点导向下降。</summary>
    public void Prewarm(CaptureElementRequest request) => _ = DetectCandidatesAsync(request with { IsPrewarm = true });

    /// <summary>选区锁定、开始拖动或截图结束：丢掉所有排队的请求，正在跑的请求在下一次跨进程调用前停下。</summary>
    public void CancelAll()
    {
        lock (_gate)
            foreach (var lane in _lanes) lane?.CancelAll();
    }

    /// <summary>截图会话结束：清掉会话内的窗口存活缓存和临时跳过名单（仍卡在调用里的进程继续跳过）。</summary>
    public void ResetSession()
    {
        lock (_gate)
        {
            _liveWindows.Clear();
            foreach (var process in _skipUntil.Keys.ToArray())
                if (!_stuckProcesses.ContainsKey(process)) _skipUntil.Remove(process);
        }
    }

    /// <summary>在锁内调用：同进程的线程优先（同一进程串行），其次空闲线程，再其次新开线程，最后选最不忙的。</summary>
    private Worker? PickLane(uint process, long now)
    {
        Worker? idle = null;
        var emptySlot = -1;
        Worker? leastBusy = null;
        var leastBusyFor = TimeSpan.MaxValue;
        for (var index = 0; index < _lanes.Length; index++)
        {
            var lane = _lanes[index];
            if (lane is { Dead: true }) _lanes[index] = lane = null;
            if (lane is null) { if (emptySlot < 0) emptySlot = index; continue; }
            if (lane.Serves(process)) return lane;
            if (idle is null && lane.IsIdle) idle = lane;
            var busy = lane.BusyFor(now);
            if (busy < leastBusyFor) { leastBusyFor = busy; leastBusy = lane; }
        }
        if (idle is not null) return idle;
        if (emptySlot >= 0 && now >= _spawnBlockedUntil) return _lanes[emptySlot] = new Worker(this);
        return leastBusy;
    }

    private void Watch()
    {
        List<uint>? cancel = null;
        try
        {
            lock (_gate)
            {
                var now = Environment.TickCount64;
                var active = false;
                for (var index = 0; index < _lanes.Length; index++)
                {
                    var lane = _lanes[index];
                    if (lane is null) continue;
                    if (lane.Dead) { _lanes[index] = null; continue; }
                    if (lane.BusyFor(now) > AbandonAfter)
                    {
                        var process = lane.RunningProcess;
                        _skipUntil[process] = now + SkipHungMilliseconds;
                        _stuckProcesses[process] = _stuckProcesses.GetValueOrDefault(process) + 1;
                        lane.Abandon();
                        _lanes[index] = null;
                        _abandonTimes.Enqueue(now);
                        while (_abandonTimes.Count > 0 && now - _abandonTimes.Peek() > AbandonWindowMilliseconds) _abandonTimes.Dequeue();
                        if (_abandonTimes.Count >= MaximumAbandonsInWindow) _spawnBlockedUntil = now + SpawnCooldownMilliseconds;
                        Log.Warn($"截图元素识别：进程 {process} 无响应，已放弃该线程（{_abandonTimes.Count} 次 / 10 分钟）");
                        continue;
                    }
                    if (lane.CallBusyFor(now) > CancelCallAfter && lane.ThreadId != 0) (cancel ??= []).Add(lane.ThreadId);
                    if (lane.IsActive) active = true;
                }
                if (!active && _watchdogRunning)
                {
                    _watchdogRunning = false;
                    _watchdog.Change(Timeout.Infinite, Timeout.Infinite);
                }
            }
            // CoCancelCall 可能要等对方回应，放在锁外，界面线程投递请求不会被它挡住。
            if (cancel is not null)
                foreach (var thread in cancel) _ = CoCancelCall(thread, 0);
        }
        catch (Exception error) { Log.Error("截图元素识别看门狗失败", error); }
    }

    private void Skip(uint process, long milliseconds)
    {
        lock (_gate) _skipUntil[process] = Environment.TickCount64 + milliseconds;
    }

    private void OnAbandonedExit(uint process)
    {
        lock (_gate)
        {
            if (!_stuckProcesses.TryGetValue(process, out var count)) return;
            if (count <= 1) _stuckProcesses.Remove(process);
            else _stuckProcesses[process] = count - 1;
        }
    }

    /// <summary>MSAA 用：会话内每个 HWND 只用 WM_NULL 探一次活，之后直接调用。</summary>
    private bool IsWindowResponsive(nint window)
    {
        lock (_gate) if (_liveWindows.Contains(window)) return true;
        if (SendMessageTimeoutW(window, 0, 0, 0, 0x0003, 100, out _) == 0) return false; // SMTO_BLOCK | SMTO_ABORTIFHUNG
        lock (_gate) _liveWindows.Add(window);
        return true;
    }

    private sealed class Job(CaptureElementRequest request)
    {
        public CaptureElementRequest Request { get; } = request;
        public TaskCompletionSource<CaptureElementDetection> Result { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private volatile bool _cancelled;
        private volatile bool _timedOut;
        public bool Cancelled => _cancelled;
        public void Cancel() => _cancelled = true;
        /// <summary>这次识别里有 UIA 调用超时（UIA_E_TIMEOUT / RPC_E_CALL_CANCELED），后续不再级联重试。</summary>
        public bool TimedOut { get => _timedOut; set => _timedOut = value; }
    }

    private enum SnapshotOutcome { Completed, Partial, Aborted, Failed }

    private sealed class Worker
    {
        private readonly CaptureElementDetector _owner;
        private readonly AutoResetEvent _signal = new(false);
        private Job? _pendingHover;
        private Job? _pendingPrewarm;
        private Job? _running;
        private long _busySince;
        private long _callSince;
        private volatile uint _threadId;
        private volatile bool _abandoned;
        private bool _exited;
        private uint _abandonedProcess;

        public bool Dead { get; private set; }
        public uint ThreadId => _threadId;
        public uint RunningProcess => _running?.Request.ProcessId ?? 0;
        /// <summary>在锁内读：没有正在跑也没有排队的请求。</summary>
        public bool IsIdle => _running is null && _pendingHover is null && _pendingPrewarm is null;
        public bool IsActive => !IsIdle;

        public Worker(CaptureElementDetector owner)
        {
            _owner = owner;
            var thread = new Thread(Run) { IsBackground = true, Name = "PastePlus 截图元素识别" };
            thread.SetApartmentState(ApartmentState.MTA);
            thread.Start();
        }

        public bool Serves(uint process) =>
            _running?.Request.ProcessId == process || _pendingHover?.Request.ProcessId == process || _pendingPrewarm?.Request.ProcessId == process;

        public TimeSpan BusyFor(long now)
        {
            var since = Volatile.Read(ref _busySince);
            return since == 0 ? TimeSpan.Zero : TimeSpan.FromMilliseconds(now - since);
        }

        public TimeSpan CallBusyFor(long now)
        {
            var since = Volatile.Read(ref _callSince);
            return since == 0 ? TimeSpan.Zero : TimeSpan.FromMilliseconds(now - since);
        }

        public void BeginCall() => Volatile.Write(ref _callSince, Environment.TickCount64);
        public void EndCall() => Volatile.Write(ref _callSince, 0);

        /// <summary>在 owner 的锁内调用。同一线程上的同类请求只留最新一个。</summary>
        public Task<CaptureElementDetection> Enqueue(CaptureElementRequest request)
        {
            var job = new Job(request);
            if (_abandoned || Dead || _exited)
            {
                job.Result.TrySetResult(CaptureElementDetection.Empty);
                return job.Result.Task;
            }
            if (request.IsPrewarm)
            {
                _pendingPrewarm?.Result.TrySetResult(CaptureElementDetection.Empty);
                _pendingPrewarm = job;
            }
            else
            {
                _pendingHover?.Result.TrySetResult(CaptureElementDetection.Empty);
                _pendingHover = job;
            }
            _signal.Set();
            return job.Result.Task;
        }

        /// <summary>在 owner 的锁内调用：新悬停请求到来，旧的悬停请求作废；正在查同一窗口的让它查完（结果会进缓存）。</summary>
        public void Supersede(nint topWindow)
        {
            _pendingHover?.Result.TrySetResult(CaptureElementDetection.Empty);
            _pendingHover = null;
            if (_running is { Request.IsPrewarm: false } running && running.Request.TopWindow != topWindow) running.Cancel();
        }

        /// <summary>在 owner 的锁内调用。</summary>
        public void CancelAll()
        {
            _pendingHover?.Result.TrySetResult(CaptureElementDetection.Empty);
            _pendingPrewarm?.Result.TrySetResult(CaptureElementDetection.Empty);
            _pendingHover = null;
            _pendingPrewarm = null;
            _running?.Cancel();
        }

        /// <summary>在 owner 的锁内调用。线程本身还卡在调用里，回来后看到标记就退出。</summary>
        public void Abandon()
        {
            _abandoned = true;
            _abandonedProcess = RunningProcess;
            CancelAll();
            // 正在跑的那次也立刻给空结果，界面那边的 await 不会一直挂着引用截图窗口。
            _running?.Result.TrySetResult(CaptureElementDetection.Empty);
            if (!_exited) _signal.Set();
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
                    CancelAll();
                    _running?.Result.TrySetResult(CaptureElementDetection.Empty);
                    _running = null;
                }
            }
        }

        private void Loop()
        {
            var comInitialized = false;
            var callCancellationEnabled = false;
            UiaSession? uia = null;
            try
            {
                comInitialized = CoInitializeEx(0, 0) >= 0; // COINIT_MULTITHREADED
                if (comInitialized)
                {
                    callCancellationEnabled = CoEnableCallCancellation(0) >= 0;
                    uia = UiaSession.TryCreate();
                    if (uia is null) Log.Warn("截图元素识别：UI Automation 不可用，改用 MSAA");
                }
                lock (_owner._gate) _threadId = GetCurrentThreadId();
            }
            catch (Exception error) { Log.Error("截图元素识别线程初始化失败", error); }
            try
            {
                while (true)
                {
                    _signal.WaitOne();
                    while (true)
                    {
                        Job job;
                        lock (_owner._gate)
                        {
                            if (_abandoned) return;
                            var next = _pendingHover ?? _pendingPrewarm;
                            if (next is null) break;
                            if (next == _pendingHover) _pendingHover = null; else _pendingPrewarm = null;
                            job = next;
                            _running = job;
                            Volatile.Write(ref _busySince, Environment.TickCount64);
                        }
                        var detection = CaptureElementDetection.Empty;
                        try { if (!job.Cancelled) detection = Detect(job, uia); }
                        catch (Exception error) { Log.Error("截图元素识别失败", error); }
                        finally { EndCall(); }
                        lock (_owner._gate)
                        {
                            Volatile.Write(ref _busySince, 0);
                            _running = null;
                        }
                        job.Result.TrySetResult(_abandoned || job.Cancelled ? CaptureElementDetection.Empty : detection);
                        if (_abandoned) return;
                    }
                }
            }
            finally
            {
                lock (_owner._gate)
                {
                    _exited = true;
                    _threadId = 0;
                    Volatile.Write(ref _busySince, 0);
                    _signal.Dispose();
                }
                uia?.Dispose();
                if (callCancellationEnabled) _ = CoDisableCallCancellation(0);
                if (comInitialized) CoUninitialize();
                if (_abandoned) _owner.OnAbandonedExit(_abandonedProcess);
            }
        }

        private CaptureElementDetection Detect(Job job, UiaSession? uia)
        {
            var request = job.Request;
            var index = request.Index;
            if (index is not null && Cached(index, request) is { } cached) return cached;
            // 无响应的窗口不碰：UIA / MSAA 都会给它发 WM_GETOBJECT。
            if (IsHungAppWindow(request.TopWindow))
            {
                _owner.Skip(request.ProcessId, SkipUnresponsiveMilliseconds);
                return CaptureElementDetection.Empty;
            }

            if (uia is not null)
            {
                if (index is not null && !CaptureElementPolicy.IsLazyAccessibilityWindowClass(request.TopWindowClass)
                    && index.TryBeginWindowSnapshot(request.TopWindow))
                {
                    var outcome = uia.Snapshot(this, job, request.TopWindow, index);
                    if (outcome == SnapshotOutcome.Aborted) index.AbortWindowSnapshot(request.TopWindow);
                    if (outcome is SnapshotOutcome.Completed or SnapshotOutcome.Partial && Cached(index, request) is { } snapshot) return snapshot;
                }
                if (job.Cancelled) return CaptureElementDetection.Empty;
                if (!job.TimedOut)
                {
                    var descent = uia.Descend(this, job, request);
                    if (descent.Detection.Candidates.Count > 0 || descent.HadTree || job.Cancelled) return descent.Detection;
                }
                // UIA 超时说明目标程序正忙，MSAA 只会再等一轮，这次直接放弃，退回子窗口 / 窗口吸附。
                if (job.TimedOut) return CaptureElementDetection.Empty;
            }

            if (job.Cancelled) return CaptureElementDetection.Empty;
            var msaa = Msaa(job, request);
            if (index is not null && msaa.Candidates.Count > 0)
            {
                var elements = new CachedCaptureElement[msaa.Candidates.Count];
                for (var i = 0; i < elements.Length; i++)
                    elements[i] = new CachedCaptureElement(msaa.Candidates[i].Bounds, msaa.Candidates[i].Kind, msaa.Candidates[i].Depth);
                index.AddRange(request.TopWindow, elements);
            }
            return msaa;
        }

        private static CaptureElementDetection? Cached(CaptureSpatialIndex index, CaptureElementRequest request)
        {
            var hit = index.LookupWindow(request.TopWindow, request.WindowBounds, request.X, request.Y, request.Scale);
            return hit.IsCovered ? new CaptureElementDetection(hit.Candidates, hit.Preferred) : null;
        }

        // ---- MSAA 兜底 ----

        private CaptureElementDetection Msaa(Job job, CaptureElementRequest request)
        {
            var result = MsaaFrom(job, request, request.HitWindow);
            if (result.Candidates.Count == 0 && request.HitWindow != request.TopWindow && !job.Cancelled)
                result = MsaaFrom(job, request, request.TopWindow);
            return result;
        }

        private CaptureElementDetection MsaaFrom(Job job, CaptureElementRequest request, nint window)
        {
            var started = Stopwatch.GetTimestamp();
            bool CanCall() => !job.Cancelled && Stopwatch.GetElapsedTime(started) < CaptureElementPolicy.Budget;

            if (!_owner.IsWindowResponsive(window))
            {
                _owner.Skip(request.ProcessId, SkipUnresponsiveMilliseconds);
                return CaptureElementDetection.Empty;
            }

            var owned = new List<nint>();
            try
            {
                var iid = AccessibleId;
                BeginCall();
                var hr = AccessibleObjectFromWindow(window, 0xFFFFFFFC, &iid, out var root); // OBJID_CLIENT
                EndCall();
                if (hr < 0 || root == 0) return CaptureElementDetection.Empty;
                owned.Add(root);

                // 一层层 accHitTest 到最深的元素；返回简单子元素（VT_I4）时停在它的父对象上。S_FALSE 表示点不在对象里。
                var element = root;
                var child = 0;
                var hitAnything = false;
                for (var depth = 0; depth < CaptureElementPolicy.MaximumHitDepth && CanCall(); depth++)
                {
                    Variant hit = default;
                    BeginCall();
                    hr = HitTest(element, request.X, request.Y, &hit);
                    EndCall();
                    if (hr != 0) { _ = VariantClear(&hit); break; }
                    hitAnything = true;
                    if (hit.Type == VtDispatch && hit.Pointer != 0)
                    {
                        var next = QueryAccessible(hit.Pointer);
                        _ = VariantClear(&hit);
                        if (next == 0) break;
                        if (SameObject(next, element)) { Release(next); break; }
                        owned.Add(next);
                        element = next;
                        continue;
                    }
                    if (hit.Type == VtI4) child = hit.Int;
                    _ = VariantClear(&hit);
                    break;
                }
                if (!hitAnything) return CaptureElementDetection.Empty;

                // 从最深处往上收集候选（与 mac 的 collectAncestors 相同），整窗大小的祖先以上都不用再看。
                var candidates = new List<CaptureElementCandidate>();
                for (var level = 0; level < CaptureElementPolicy.MaximumParentDepth && CanCall(); level++)
                {
                    BeginCall();
                    var bounds = Location(element, child);
                    EndCall();
                    if (bounds is { } rect)
                    {
                        if (CaptureElementPolicy.IsWindowSized(CaptureElementPolicy.Intersect(rect, request.WindowBounds) ?? rect, request.WindowBounds)) break;
                        // 先做本地的尺寸 / 位置筛选，过了才去问角色和状态，省掉没用的跨进程调用。
                        if (CaptureElementPolicy.Usable(rect, request.X, request.Y, request.WindowBounds, request.Scale) is { } usable && CanCall())
                        {
                            BeginCall();
                            var visible = IsVisible(element, child);
                            var kind = visible ? Role(element, child) : CaptureElementKind.Ignored;
                            EndCall();
                            if (kind != CaptureElementKind.Ignored)
                                candidates.Add(new CaptureElementCandidate(usable, kind, CaptureElementPolicy.MaximumParentDepth - level));
                        }
                    }
                    if (child != 0) { child = 0; continue; }
                    if (!CanCall()) break;
                    BeginCall();
                    var parent = Parent(element);
                    EndCall();
                    if (parent == 0) break;
                    if (SameObject(parent, element)) { Release(parent); break; }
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

    // ---- UI Automation（CsWin32 生成的原生 COM 结构体指针，不经过封送，兼容 Native AOT） ----

    private static readonly Guid UiAutomation8ClassId = new("E22AD333-B25F-460C-83D0-0581107395C9");
    private static readonly Guid UiAutomationClassId = new("FF48DBA4-60EF-4201-AA87-54103EEF594E");
    private const int UiaTimeoutResult = unchecked((int)0x80131505);   // UIA_E_TIMEOUT
    private const int CallCanceledResult = unchecked((int)0x80010002); // RPC_E_CALL_CANCELED

    private static bool IsTimeout(HRESULT result) => result.Value is UiaTimeoutResult or CallCanceledResult;

    /// <summary>一次点导向下降的结果：<see cref="HadTree"/> 为 false 表示 UIA 根本没给出子树。</summary>
    private readonly record struct DescentResult(CaptureElementDetection Detection, bool HadTree);

    private sealed class UiaSession : IDisposable
    {
        private IUIAutomation* _automation;
        private IUIAutomationCacheRequest* _cache;
        private IUIAutomationCondition* _all;

        private UiaSession(IUIAutomation* automation, IUIAutomationCacheRequest* cache, IUIAutomationCondition* all)
        {
            _automation = automation;
            _cache = cache;
            _all = all;
        }

        /// <summary>按显式 CLSID / IID 创建（不依赖 typeof(T).GUID），CUIAutomation8 优先，Windows 7 级别退回 CUIAutomation。</summary>
        public static UiaSession? TryCreate()
        {
            IUIAutomation* automation = null;
            IUIAutomationCacheRequest* cache = null;
            IUIAutomationCondition* all = null;
            try
            {
                var iid = IUIAutomation.IID_Guid;
                var classId = UiAutomation8ClassId;
                void* instance = null;
                if (CoCreateInstance(&classId, 0, 1 /* CLSCTX_INPROC_SERVER */, &iid, &instance) < 0 || instance is null)
                {
                    classId = UiAutomationClassId;
                    instance = null;
                    if (CoCreateInstance(&classId, 0, 1, &iid, &instance) < 0 || instance is null) return null;
                }
                automation = (IUIAutomation*)instance;
                // Windows 8+：连接与单次事务都不能超过 150ms，卡住的程序很快返回 UIA_E_TIMEOUT。
                var iid2 = IUIAutomation2.IID_Guid;
                void* second = null;
                if (automation->QueryInterface(&iid2, &second).Succeeded && second is not null)
                {
                    var automation2 = (IUIAutomation2*)second;
                    _ = automation2->put_ConnectionTimeout(UiaTimeoutMilliseconds);
                    _ = automation2->put_TransactionTimeout(UiaTimeoutMilliseconds);
                    automation2->Release();
                }
                if (automation->CreateCacheRequest(&cache).Failed || cache is null) return null;
                if (cache->AddProperty(UIA_PROPERTY_ID.UIA_BoundingRectanglePropertyId).Failed
                    || cache->AddProperty(UIA_PROPERTY_ID.UIA_ControlTypePropertyId).Failed
                    || cache->AddProperty(UIA_PROPERTY_ID.UIA_IsOffscreenPropertyId).Failed) return null;
                if (automation->CreateTrueCondition(&all).Failed || all is null) return null;
                var session = new UiaSession(automation, cache, all);
                automation = null; cache = null; all = null;
                return session;
            }
            catch (Exception error)
            {
                Log.Error("创建 UI Automation 失败", error);
                return null;
            }
            finally
            {
                if (all is not null) all->Release();
                if (cache is not null) cache->Release();
                if (automation is not null) automation->Release();
            }
        }

        public void Dispose()
        {
            if (_all is not null) { _all->Release(); _all = null; }
            if (_cache is not null) { _cache->Release(); _cache = null; }
            if (_automation is not null) { _automation->Release(); _automation = null; }
        }

        private IUIAutomationElement* Root(Worker worker, Job job, nint window)
        {
            if (job.Cancelled || job.TimedOut) return null;
            IUIAutomationElement* root = null;
            worker.BeginCall();
            var hr = _automation->ElementFromHandleBuildCache((HWND)(void*)window, _cache, &root);
            worker.EndCall();
            if (IsTimeout(hr)) job.TimedOut = true;
            if (hr.Failed && root is not null) { root->Release(); root = null; }
            return root;
        }

        private IUIAutomationElementArray* Children(Worker worker, Job job, IUIAutomationElement* element)
        {
            if (job.Cancelled || job.TimedOut) return null;
            IUIAutomationElementArray* children = null;
            worker.BeginCall();
            var hr = element->FindAllBuildCache(TreeScope.TreeScope_Children, _all, _cache, &children);
            worker.EndCall();
            if (IsTimeout(hr)) job.TimedOut = true;
            if (hr.Failed && children is not null) { children->Release(); children = null; }
            return children;
        }

        /// <summary>只读本地缓存的属性，不发跨进程调用。屏幕外的节点返回 false。</summary>
        private static bool Read(IUIAutomationElement* element, out CaptureRegion bounds, out int controlType)
        {
            bounds = default;
            controlType = 0;
            RECT rect;
            if (element->get_CachedBoundingRectangle(&rect).Failed) return false;
            BOOL offscreen;
            if (element->get_CachedIsOffscreen(&offscreen).Succeeded && offscreen) return false;
            UIA_CONTROLTYPE_ID type;
            if (element->get_CachedControlType(&type).Succeeded) controlType = (int)type;
            bounds = new CaptureRegion(rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top);
            return true;
        }

        private static CachedCaptureElement Node(CaptureRegion bounds, int controlType, int depth) =>
            new(bounds, CaptureElementPolicy.KindForUiaControlType(controlType), depth, CaptureElementPolicy.IsLeafUiaControlType(controlType));

        /// <summary>
        /// 有上限的整树快照（广度优先，每个容器一次 FindAllBuildCache 往返）：在 <see cref="SnapshotNodeCap"/> 个节点、
        /// <see cref="SnapshotBudget"/> 内完成就把窗口标记为完整，之后该窗口的悬停全部走缓存。
        /// 节点上限、时间预算和取消在每个子节点上都检查；没枚举完的容器不标记“子节点已枚举”。
        /// </summary>
        public SnapshotOutcome Snapshot(Worker worker, Job job, nint window, CaptureSpatialIndex index)
        {
            var started = Stopwatch.GetTimestamp();
            var root = Root(worker, job, window);
            if (root is null) return job.Cancelled ? SnapshotOutcome.Aborted : SnapshotOutcome.Failed;
            var nodes = new List<CachedCaptureElement>();
            var queue = new Queue<(nint Element, int Node)>();
            if (Read(root, out var rootBounds, out var rootType) && rootBounds.IsValid)
            {
                nodes.Add(Node(rootBounds, rootType, 0));
                queue.Enqueue(((nint)root, 0));
            }
            else queue.Enqueue(((nint)root, -1));
            var aborted = false;
            var truncated = false;
            var rootHadChildren = false;
            bool OverBudget() => nodes.Count >= SnapshotNodeCap || Stopwatch.GetElapsedTime(started) >= SnapshotBudget;
            try
            {
                while (queue.Count > 0)
                {
                    if (job.Cancelled) { aborted = true; break; }
                    if (job.TimedOut || OverBudget()) { truncated = true; break; }
                    var (pointer, nodeIndex) = queue.Dequeue();
                    var element = (IUIAutomationElement*)pointer;
                    var depth = nodeIndex >= 0 ? nodes[nodeIndex].Depth : 0;
                    var children = Children(worker, job, element);
                    element->Release();
                    if (children is null) { if (job.TimedOut) truncated = true; continue; }
                    var enumerated = true;
                    try
                    {
                        int length;
                        if (children->get_Length(&length).Failed) continue;
                        if (depth == 0 && length > 0) rootHadChildren = true;
                        for (var i = 0; i < length; i++)
                        {
                            if (job.Cancelled) { aborted = true; enumerated = false; break; }
                            if (OverBudget()) { truncated = true; enumerated = false; break; }
                            IUIAutomationElement* child = null;
                            if (children->GetElement(i, &child).Failed || child is null) continue;
                            if (!Read(child, out var childBounds, out var type)) { child->Release(); continue; }
                            var leaf = CaptureElementPolicy.IsLeafUiaControlType(type);
                            var childIndex = -1;
                            if (childBounds.IsValid)
                            {
                                childIndex = nodes.Count;
                                nodes.Add(Node(childBounds, type, depth + 1));
                            }
                            if (!leaf && depth + 1 < CaptureElementPolicy.MaximumHitDepth) queue.Enqueue(((nint)child, childIndex));
                            else child->Release();
                        }
                        // 根节点一个子节点都没有（Chromium 还没建树）不能当成“窗口是空的”。
                        if (enumerated && nodeIndex >= 0 && (depth > 0 || length > 0))
                            nodes[nodeIndex] = nodes[nodeIndex] with { ChildrenEnumerated = true };
                    }
                    finally { children->Release(); }
                    if (aborted || truncated) break;
                }
            }
            finally
            {
                while (queue.Count > 0) ((IUIAutomationElement*)queue.Dequeue().Element)->Release();
            }
            // 取消了，或根节点一个子节点都没有（树还没建好）：不写缓存，释放快照占用，下次再试。
            if (aborted || !truncated && !rootHadChildren) return SnapshotOutcome.Aborted;
            var complete = !truncated && rootHadChildren;
            var stored = index.AddRange(window, nodes, markComplete: complete);
            return complete && stored ? SnapshotOutcome.Completed : SnapshotOutcome.Partial;
        }

        /// <summary>
        /// 点导向下降：先从指针下最深的子窗口起步，它没有子树再从顶层窗口起步。
        /// </summary>
        public DescentResult Descend(Worker worker, Job job, CaptureElementRequest request)
        {
            var result = request.HitWindow != request.TopWindow ? DescendFrom(worker, job, request, request.HitWindow) : default;
            if (!result.HadTree && !job.Cancelled && !job.TimedOut)
                result = DescendFrom(worker, job, request, request.TopWindow);
            return result.Detection is null ? new DescentResult(CaptureElementDetection.Empty, false) : result;
        }

        /// <summary>
        /// 每层一次 FindAllBuildCache 取回全部子节点，选包含指针的最小那个继续往下；沿途所有兄弟节点都写进缓存，
        /// 一次悬停就能覆盖整条工具栏 / 侧栏。只有完整枚举过子节点的容器才标记“子节点已枚举”：
        /// 取消、超时、超预算或根节点一个子节点都没有时都不标记，否则冷启动的浏览器窗口会被永久判成“已覆盖”。
        /// </summary>
        private DescentResult DescendFrom(Worker worker, Job job, CaptureElementRequest request, nint window)
        {
            var started = Stopwatch.GetTimestamp();
            var root = Root(worker, job, window);
            if (root is null) return new DescentResult(CaptureElementDetection.Empty, false);

            bool OutOfTime() => job.Cancelled || job.TimedOut || Stopwatch.GetElapsedTime(started) >= CaptureElementPolicy.Budget;
            var hadTree = false;
            var chain = new List<CaptureElementCandidate>();
            var discovered = new List<CachedCaptureElement>();
            var current = root;
            IUIAutomationElement* best = null;
            var currentNode = -1;
            if (Read(current, out var rootBounds, out var rootType) && rootBounds.IsValid)
            {
                currentNode = discovered.Count;
                discovered.Add(Node(rootBounds, rootType, 0));
                chain.Add(new CaptureElementCandidate(rootBounds, CaptureElementPolicy.KindForUiaControlType(rootType), 0));
            }
            try
            {
                for (var depth = 0; depth < CaptureElementPolicy.MaximumHitDepth; depth++)
                {
                    if (OutOfTime()) break;
                    var children = Children(worker, job, current);
                    if (children is null) break;
                    var bestNode = -1;
                    var bestType = 0;
                    var bestArea = long.MaxValue;
                    var enumerated = true;
                    try
                    {
                        int length;
                        if (children->get_Length(&length).Failed) break;
                        if (length > 0) hadTree = true;
                        for (var i = 0; i < length; i++)
                        {
                            if (OutOfTime()) { enumerated = false; break; }
                            IUIAutomationElement* child = null;
                            if (children->GetElement(i, &child).Failed || child is null) continue;
                            if (!Read(child, out var childBounds, out var type) || !childBounds.IsValid) { child->Release(); continue; }
                            var nodeIndex = discovered.Count;
                            discovered.Add(Node(childBounds, type, depth + 1));
                            var area = (long)childBounds.Width * childBounds.Height;
                            if (CaptureElementPolicy.Contains(childBounds, request.X, request.Y) && area < bestArea)
                            {
                                if (best is not null) best->Release();
                                best = child;
                                bestNode = nodeIndex;
                                bestType = type;
                                bestArea = area;
                            }
                            else child->Release();
                        }
                        if (enumerated && currentNode >= 0 && (depth > 0 || length > 0))
                            discovered[currentNode] = discovered[currentNode] with { ChildrenEnumerated = true };
                    }
                    finally { children->Release(); }
                    if (best is null) break;
                    current->Release();
                    current = best;
                    best = null;
                    currentNode = bestNode;
                    var node = discovered[bestNode];
                    chain.Add(new CaptureElementCandidate(node.Bounds, node.Kind, node.Depth));
                    if (CaptureElementPolicy.IsLeafUiaControlType(bestType)) break;
                }
            }
            finally
            {
                if (best is not null) best->Release();
                current->Release();
            }

            if (hadTree) request.Index?.AddRange(request.TopWindow, discovered);
            var candidates = new List<CaptureElementCandidate>(chain.Count);
            for (var i = chain.Count - 1; i >= 0; i--)
            {
                var item = chain[i];
                if (item.Kind == CaptureElementKind.Ignored) continue;
                if (CaptureElementPolicy.Usable(item.Bounds, request.X, request.Y, request.WindowBounds, request.Scale) is { } usable)
                    candidates.Add(item with { Bounds = usable });
            }
            return new DescentResult(new CaptureElementDetection(candidates, CaptureElementPolicy.PickBest(candidates)), hadTree);
        }
    }

    // ---- IAccessible 的 vtable 调用（IUnknown 3 个 + IDispatch 4 个之后的顺序见 oleacc.idl） ----

    private static readonly Guid AccessibleId = new("618736E0-3C3D-11CF-810C-00AA00389B71");
    private static readonly Guid UnknownId = new("00000000-0000-0000-C000-000000000046");
    private const ushort VtI4 = 3;
    private const ushort VtBstr = 8;
    private const ushort VtDispatch = 9;
    private const int StateInvisible = 0x8000;
    private const int StateOffscreen = 0x10000;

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

    private static nint Query(nint instance, Guid iid)
    {
        nint result = 0;
        return ((delegate* unmanaged<nint, Guid*, nint*, int>)Table(instance)[0])(instance, &iid, &result) >= 0 ? result : 0;
    }

    private static nint QueryAccessible(nint instance) => Query(instance, AccessibleId);

    /// <summary>COM 对象身份要比较 IUnknown 指针（代理上的这次 QueryInterface 在本进程完成）。</summary>
    private static bool SameObject(nint a, nint b)
    {
        if (a == b) return true;
        var ua = Query(a, UnknownId);
        var ub = Query(b, UnknownId);
        try { return ua != 0 && ua == ub; }
        finally
        {
            if (ua != 0) Release(ua);
            if (ub != 0) Release(ub);
        }
    }

    private static nint Parent(nint accessible)
    {
        nint dispatch = 0;
        if (((delegate* unmanaged<nint, nint*, int>)Table(accessible)[7])(accessible, &dispatch) < 0 || dispatch == 0) return 0;
        var parent = QueryAccessible(dispatch);
        Release(dispatch);
        return parent;
    }

    /// <summary>取不到角色时按容器处理（不能让未知角色排在容器前面）。</summary>
    private static CaptureElementKind Role(nint accessible, int child)
    {
        Variant role = default;
        var target = new Variant { Type = VtI4, Int = child };
        if (((delegate* unmanaged<nint, Variant, Variant*, int>)Table(accessible)[13])(accessible, target, &role) < 0) return CaptureElementKind.Container;
        // Chromium 对没有 MSAA 对应的角色返回标签名字符串（如 div），按容器处理。
        var kind = role.Type switch
        {
            VtI4 => CaptureElementPolicy.KindForMsaaRole(role.Int),
            _ => CaptureElementKind.Container,
        };
        _ = VariantClear(&role);
        return kind;
    }

    private static bool IsVisible(nint accessible, int child)
    {
        Variant state = default;
        var target = new Variant { Type = VtI4, Int = child };
        if (((delegate* unmanaged<nint, Variant, Variant*, int>)Table(accessible)[14])(accessible, target, &state) < 0) return true;
        var visible = state.Type != VtI4 || (state.Int & (StateInvisible | StateOffscreen)) == 0;
        _ = VariantClear(&state);
        return visible;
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

    [LibraryImport("ole32.dll")] private static partial int CoCreateInstance(Guid* classId, nint outer, uint context, Guid* iid, void** instance);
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
