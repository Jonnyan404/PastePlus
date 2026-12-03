using System.Diagnostics;
using System.Runtime.InteropServices;
using PastePlus.Core.Diagnostics;
using PastePlus.Core.Recording;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Media.Audio;
using Windows.Win32.System.Com;

namespace PastePlus.Native.Recording;

public enum AudioSourceKind { System, Microphone }

/// <summary>
/// 用 WASAPI 共享模式采集一路声音：系统声音走默认播放设备的回环（loopback），麦克风走默认录音设备。
/// 每包数据带着采集时刻（QPC）换算到录屏时间轴，推给 <see cref="AudioMixer"/>。
/// </summary>
/// <remarks>
/// 只在录 MP4 且用户打开了对应开关时启动；独立线程轮询（每 10 ms），不用事件模式（旧版 Windows 的回环流不发事件）。
/// 设备被拔掉、切换默认设备时这一路停止，其余部分照常录制。
/// </remarks>
public sealed unsafe class AudioCapture : IDisposable
{
    private const uint LoopbackFlag = 0x00020000;          // AUDCLNT_STREAMFLAGS_LOOPBACK
    private const uint AutoConvertFlag = 0x80000000;       // AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
    private const uint DefaultQualityFlag = 0x08000000;    // AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY
    private const uint SilentFlag = 0x2;                   // AUDCLNT_BUFFERFLAGS_SILENT
    private const uint TimestampErrorFlag = 0x4;           // AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR
    private const int AccessDeniedCode = unchecked((int)0x80070005); // E_ACCESSDENIED：隐私设置里关掉了麦克风
    private const ushort FormatExtensible = 0xFFFE;
    private const ushort FormatPcm = 1;
    private const ushort FormatFloat = 3;
    private static readonly Guid SubtypeFloat = new("00000003-0000-0010-8000-00aa00389b71");
    private static readonly Guid SubtypePcm = new("00000001-0000-0010-8000-00aa00389b71");
    private static readonly Guid DeviceEnumeratorClass = new("BCDE0395-E52F-467C-8E3D-C4579291692E");

    private readonly AudioSourceKind _kind;
    private readonly AudioMixer _mixer;
    private readonly int _source;
    private readonly Func<long?> _origin;
    private readonly Thread _thread;
    private readonly ManualResetEventSlim _ready = new();
    private volatile bool _stop;
    private string? _failure;

    private AudioCapture(AudioSourceKind kind, AudioMixer mixer, int source, Func<long?> origin)
    {
        _kind = kind;
        _mixer = mixer;
        _source = source;
        _origin = origin;
        _thread = new Thread(Run) { IsBackground = true, Name = kind == AudioSourceKind.System ? "PastePlus 系统声音" : "PastePlus 麦克风", Priority = ThreadPriority.AboveNormal };
    }

    /// <summary>
    /// 启动采集，等到设备真正开始工作（最多 3 秒）。失败时返回 null，并在 <paramref name="failure"/> 里给出可以直接告诉用户的原因。
    /// </summary>
    /// <param name="origin">
    /// 录屏时间轴的零点（QPC，换算成 100 纳秒），与视频时钟同时取；录制开始之前返回 null，这期间的声音丢掉。
    /// 设备要先打开才能开始录，零点不能在打开之前定死，否则声音会比画面提前。
    /// </param>
    public static AudioCapture? Start(AudioSourceKind kind, AudioMixer mixer, int source, Func<long?> origin, out string? failure)
    {
        var capture = new AudioCapture(kind, mixer, source, origin);
        capture._thread.Start();
        if (!capture._ready.Wait(TimeSpan.FromSeconds(3)))
        {
            Interlocked.CompareExchange(ref capture._failure,
                kind == AudioSourceKind.System
                    ? L("系统声音设备没有响应", "System audio device did not respond")
                    : L("麦克风没有响应", "Microphone did not respond"), null);
            capture.Dispose();
        }
        failure = Volatile.Read(ref capture._failure);
        if (failure is null) return capture;
        Log.Warn($"{capture._thread.Name}不可用：{failure}");
        return null;
    }

    /// <summary>QPC 计数换算成 100 纳秒（WASAPI 给出的采集时刻用的是这个单位）。</summary>
    public static long Now100ns() => (long)((Int128)Stopwatch.GetTimestamp() * 10_000_000 / Stopwatch.Frequency);

    private void Run()
    {
        var comInitialized = PInvoke.CoInitializeEx(null, COINIT.COINIT_MULTITHREADED).Succeeded;
        IMMDeviceEnumerator* enumerator = null;
        IMMDevice* device = null;
        IAudioClient* client = null;
        IAudioCaptureClient* capture = null;
        WAVEFORMATEX* mix = null;
        var started = false;
        try
        {
            var enumeratorId = typeof(IMMDeviceEnumerator).GUID;
            var enumeratorClass = DeviceEnumeratorClass;
            PInvoke.CoCreateInstance(&enumeratorClass, null, CLSCTX.CLSCTX_ALL, &enumeratorId, (void**)&enumerator).ThrowOnFailure();
            var found = enumerator->GetDefaultAudioEndpoint(_kind == AudioSourceKind.System ? EDataFlow.eRender : EDataFlow.eCapture, ERole.eConsole, &device);
            if (found.Failed)
            {
                Interlocked.CompareExchange(ref _failure,
                    _kind == AudioSourceKind.System
                    ? L("没有找到播放设备，这段录屏不含系统声音", "No playback device found; system audio will not be recorded")
                    : L("没有找到麦克风，这段录屏不含麦克风声音", "No microphone found; microphone audio will not be recorded"), null);
                return;
            }
            var clientId = typeof(IAudioClient).GUID;
            device->Activate(&clientId, CLSCTX.CLSCTX_ALL, null, (void**)&client);

            // 先请系统直接给 48 kHz 立体声 float（系统负责重采样和声道混合）；不支持时按设备自己的格式收，再自己转换。
            var desired = new WAVEFORMATEXTENSIBLE();
            desired.Format.wFormatTag = FormatExtensible;
            desired.Format.nChannels = AudioMixer.Channels;
            desired.Format.nSamplesPerSec = AudioMixer.SampleRate;
            desired.Format.wBitsPerSample = 32;
            desired.Format.nBlockAlign = AudioMixer.Channels * 4;
            desired.Format.nAvgBytesPerSec = AudioMixer.SampleRate * AudioMixer.Channels * 4;
            desired.Format.cbSize = 22;
            desired.Samples.wValidBitsPerSample = 32;
            desired.dwChannelMask = 0x3; // 前左 + 前右
            desired.SubFormat = SubtypeFloat;
            var loopback = _kind == AudioSourceKind.System ? LoopbackFlag : 0;
            Converter converter;
            var result = client->Initialize(AUDCLNT_SHAREMODE.AUDCLNT_SHAREMODE_SHARED, loopback | AutoConvertFlag | DefaultQualityFlag, 1_000_000, 0, (WAVEFORMATEX*)&desired, null);
            if (result.Succeeded)
            {
                converter = new Converter(AudioMixer.SampleRate, AudioMixer.Channels, SampleKind.Float32);
            }
            else
            {
                if (result.Value == AccessDeniedCode) { Interlocked.CompareExchange(ref _failure, AccessDenied(), null); return; }
                client->GetMixFormat(&mix);
                converter = Converter.For(mix);
                MediaFoundation.Release(ref client);
                device->Activate(&clientId, CLSCTX.CLSCTX_ALL, null, (void**)&client);
                result = client->Initialize(AUDCLNT_SHAREMODE.AUDCLNT_SHAREMODE_SHARED, loopback, 1_000_000, 0, mix, null);
                if (result.Value == AccessDeniedCode) { Interlocked.CompareExchange(ref _failure, AccessDenied(), null); return; }
                result.ThrowOnFailure();
            }
            var captureId = typeof(IAudioCaptureClient).GUID;
            client->GetService(&captureId, (void**)&capture);
            client->Start();
            started = true;
            _ready.Set();
            Loop(capture, converter);
        }
        catch (Exception error)
        {
            if (!started)
            {
                var message = error is COMException { HResult: AccessDeniedCode }
                    ? AccessDenied()
                    : (_kind == AudioSourceKind.System
                    ? L("无法录制系统声音", "Unable to record system audio")
                    : L("无法打开麦克风", "Unable to open microphone")) + L("：", ": ") + error.Message;
                Interlocked.CompareExchange(ref _failure, message, null);
            }
            else
            {
                // 录到一半设备没了（拔掉耳机、切换默认设备）：这一路停下，剩下的时间按静音处理。
                Log.Warn($"{_thread.Name}中断：{error.Message}");
            }
        }
        finally
        {
            if (started) { try { client->Stop(); } catch (COMException) { } }
            if (mix is not null) PInvoke.CoTaskMemFree(mix);
            MediaFoundation.Release(ref capture);
            MediaFoundation.Release(ref client);
            MediaFoundation.Release(ref device);
            MediaFoundation.Release(ref enumerator);
            if (comInitialized) PInvoke.CoUninitialize();
            _ready.Set();
        }
    }

    private string AccessDenied() => _kind == AudioSourceKind.Microphone
        ? L("麦克风权限已关闭：请在 Windows 设置 › 隐私和安全性 › 麦克风 中允许桌面应用访问麦克风", "Microphone access is off. Allow desktop apps in Windows Settings › Privacy & security › Microphone.")
        : L("没有权限录制系统声音", "No permission to record system audio");

    private void Loop(IAudioCaptureClient* capture, Converter converter)
    {
        var samples = new List<float>(AudioMixer.SampleRate);
        long? nextExpected100ns = null;
        while (!_stop)
        {
            Thread.Sleep(10);
            uint packet;
            capture->GetNextPacketSize(&packet);
            while (packet > 0 && !_stop)
            {
                byte* data;
                uint frames, flags;
                ulong position, qpc;
                capture->GetBuffer(&data, &frames, &flags, &position, &qpc);
                try
                {
                    if (frames > 0 && _origin() is { } origin)
                    {
                        var packet100ns = (flags & TimestampErrorFlag) != 0 || qpc == 0
                            ? nextExpected100ns ?? Now100ns()
                            : (long)qpc;
                        nextExpected100ns = packet100ns + (long)Math.Round(frames * 10_000_000.0 / converter.InputRate);
                        samples.Clear();
                        converter.Convert(data, (int)frames, (flags & SilentFlag) != 0 || data is null, samples);
                        // 采集时刻（100 ns）→ 录屏时间轴上的帧号。
                        var startFrame = (long)Math.Round((packet100ns - origin) / 10_000_000.0 * AudioMixer.SampleRate);
                        _mixer.Push(_source, CollectionsMarshal.AsSpan(samples), startFrame);
                    }
                }
                finally
                {
                    capture->ReleaseBuffer(frames);
                }
                capture->GetNextPacketSize(&packet);
            }
        }
    }

    public void Dispose()
    {
        _stop = true;
        if (_thread.IsAlive) _thread.Join(TimeSpan.FromSeconds(2));
        // _ready 不释放：设备迟迟没响应时线程可能晚于这里才结束，还会去 Set 它。
    }

    private enum SampleKind { Float32, Int16, Int24, Int32 }

    /// <summary>把设备格式的一包数据转换成 48 kHz 交错立体声 float。</summary>
    private sealed class Converter(int rate, int channels, SampleKind kind)
    {
        private readonly AudioResampler? _resampler = rate == AudioMixer.SampleRate ? null : new AudioResampler(rate, channels);
        private float[] _scratch = [];

        public int InputRate => rate;

        public static Converter For(WAVEFORMATEX* format)
        {
            if (format->nSamplesPerSec is < 8000 or > 384000)
                throw new NotSupportedException($"不支持的采样率（{format->nSamplesPerSec} Hz）");
            var tag = format->wFormatTag;
            var bits = format->wBitsPerSample;
            if (tag == FormatExtensible && format->cbSize >= 22)
            {
                var extensible = (WAVEFORMATEXTENSIBLE*)format;
                tag = extensible->SubFormat == SubtypeFloat ? FormatFloat : extensible->SubFormat == SubtypePcm ? FormatPcm : (ushort)0;
            }
            var kind = tag == FormatFloat && bits == 32 ? SampleKind.Float32
                : tag == FormatPcm && bits == 16 ? SampleKind.Int16
                : tag == FormatPcm && bits == 24 ? SampleKind.Int24
                : tag == FormatPcm && bits == 32 ? SampleKind.Int32
                : throw new NotSupportedException($"不支持的声音格式（{tag}，{bits} 位）");
            return new Converter((int)format->nSamplesPerSec, Math.Max(1, (int)format->nChannels), kind);
        }

        public void Convert(byte* data, int frames, bool silent, List<float> output)
        {
            var count = frames * channels;
            if (_scratch.Length < count) _scratch = new float[count];
            var samples = _scratch.AsSpan(0, count);
            if (silent) samples.Clear();
            else
            {
                switch (kind)
                {
                    case SampleKind.Float32: new ReadOnlySpan<float>(data, count).CopyTo(samples); break;
                    case SampleKind.Int16:
                        for (var index = 0; index < count; index++) samples[index] = ((short*)data)[index] / 32768f;
                        break;
                    case SampleKind.Int24:
                        for (var index = 0; index < count; index++)
                        {
                            var b = data + index * 3;
                            samples[index] = (b[0] << 8 | b[1] << 16 | b[2] << 24) / 2147483648f;
                        }
                        break;
                    default:
                        for (var index = 0; index < count; index++) samples[index] = ((int*)data)[index] / 2147483648f;
                        break;
                }
            }
            if (_resampler is not null)
            {
                _resampler.Process(samples, output);
                return;
            }
            for (var frame = 0; frame < frames; frame++)
            {
                var left = samples[frame * channels];
                output.Add(left);
                output.Add(channels > 1 ? samples[frame * channels + 1] : left);
            }
        }
    }
}
