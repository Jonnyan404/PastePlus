using PastePlus.Core.Diagnostics;
using Windows.Win32;
using Windows.Win32.Foundation;
using Windows.Win32.Media.MediaFoundation;

namespace PastePlus.Native.Recording;

/// <summary>Media Foundation 的进程级启动 / 关闭（引用计数）和媒体类型的小工具。</summary>
internal static unsafe class MediaFoundation
{
    private static readonly Lock Gate = new();
    private static int _users;

    public static void Startup()
    {
        lock (Gate)
        {
            if (_users == 0) PInvoke.MFStartup(PInvoke.MF_VERSION, PInvoke.MFSTARTUP_FULL).ThrowOnFailure();
            _users++;
        }
    }

    public static void Shutdown()
    {
        lock (Gate)
        {
            if (_users <= 0) return;
            if (--_users == 0) PInvoke.MFShutdown();
        }
    }

    public static IMFMediaType* CreateType()
    {
        IMFMediaType* type;
        PInvoke.MFCreateMediaType(&type).ThrowOnFailure();
        return type;
    }

    public static void SetGuid(IMFMediaType* type, Guid key, Guid value) => type->SetGUID(&key, &value);

    public static void SetUInt32(IMFMediaType* type, Guid key, uint value) => type->SetUINT32(&key, value);

    /// <summary>MF 的 UINT64 打包属性（帧尺寸、帧率、像素宽高比）：高 32 位 / 低 32 位。</summary>
    public static void SetPair(IMFMediaType* type, Guid key, uint high, uint low) => type->SetUINT64(&key, (ulong)high << 32 | low);

    public static (uint High, uint Low) GetPair(IMFMediaType* type, Guid key)
    {
        ulong value;
        type->GetUINT64(&key, &value);
        return ((uint)(value >> 32), (uint)value);
    }

    public static void Release<T>(ref T* pointer) where T : unmanaged
    {
        if (pointer is null) return;
        ((Windows.Win32.System.Com.IUnknown*)pointer)->Release();
        pointer = null;
    }
}

/// <summary>
/// 边录边编码的 MP4 写入器（Media Foundation Sink Writer）：BGRA 帧 → H.264，16 位 PCM → AAC。
/// 内存不随时长增长；能用显卡编码器时用显卡（<c>MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS</c>），不行就退回系统软件编码器。
/// </summary>
/// <remarks>输入声明为“自上而下”的 RGB32（默认步长为正），不必再把像素上下翻转。所有方法在调用线程上同步执行，外部负责串行。</remarks>
public sealed unsafe class MediaWriter : IDisposable
{
    public const int AudioSampleRate = 48000;
    public const int AudioChannels = 2;

    private IMFSinkWriter* _writer;
    private readonly uint _video;
    private readonly uint _audio = uint.MaxValue;
    private readonly int _width;
    private readonly int _height;
    private bool _finished;

    private MediaWriter(IMFSinkWriter* writer, uint video, uint audio, int width, int height)
    {
        _writer = writer;
        _video = video;
        _audio = audio;
        _width = width;
        _height = height;
    }

    public int Width => _width;
    public int Height => _height;
    public bool HasAudio => _audio != uint.MaxValue;

    /// <summary>
    /// 创建写入器。<paramref name="audio"/> 为 true 时加一条 48 kHz 立体声 AAC 音轨（192 kbps）。
    /// 先试显卡编码，失败时自动改用软件编码；两次都失败才抛出。
    /// </summary>
    public static MediaWriter Create(string path, int width, int height, int fps, int bitrate, bool audio, bool allowHardware = true)
    {
        if (!allowHardware) return Create(path, width, height, fps, bitrate, audio, hardware: false, passthroughAudio: null);
        try
        {
            return Create(path, width, height, fps, bitrate, audio, hardware: true, passthroughAudio: null);
        }
        catch (Exception error)
        {
            Log.Warn($"显卡视频编码不可用，改用软件编码：{error.Message}");
            try { File.Delete(path); } catch (IOException) { }
            return Create(path, width, height, fps, bitrate, audio, hardware: false, passthroughAudio: null);
        }
    }

    /// <summary>自动运镜重新渲染用：音轨直接沿用原文件里已经编码好的 AAC（不重新编码）。</summary>
    internal static MediaWriter CreateWithAudioPassthrough(string path, int width, int height, int fps, int bitrate, IMFMediaType* audioType)
    {
        try
        {
            return Create(path, width, height, fps, bitrate, audioType is not null, hardware: true, passthroughAudio: audioType);
        }
        catch (Exception error)
        {
            Log.Warn($"显卡视频编码不可用，改用软件编码：{error.Message}");
            try { File.Delete(path); } catch (IOException) { }
            return Create(path, width, height, fps, bitrate, audioType is not null, hardware: false, passthroughAudio: audioType);
        }
    }

    private static MediaWriter Create(string path, int width, int height, int fps, int bitrate, bool audio, bool hardware, IMFMediaType* passthroughAudio)
    {
        if (width < 2 || height < 2 || width % 2 != 0 || height % 2 != 0) throw new ArgumentOutOfRangeException(nameof(width), "视频尺寸必须是正偶数");
        MediaFoundation.Startup();
        var transferred = false;
        IMFAttributes* attributes = null;
        IMFSinkWriter* writer = null;
        IMFMediaType* videoOut = null, videoIn = null, audioOut = null, audioIn = null;
        try
        {
            PInvoke.MFCreateAttributes(&attributes, 2).ThrowOnFailure();
            var hardwareKey = PInvoke.MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS;
            attributes->SetUINT32(&hardwareKey, hardware ? 1u : 0u);
            PInvoke.MFCreateSinkWriterFromURL(path, null, attributes, &writer).ThrowOnFailure();

            videoOut = MediaFoundation.CreateType();
            MediaFoundation.SetGuid(videoOut, PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Video);
            MediaFoundation.SetGuid(videoOut, PInvoke.MF_MT_SUBTYPE, PInvoke.MFVideoFormat_H264);
            MediaFoundation.SetUInt32(videoOut, PInvoke.MF_MT_AVG_BITRATE, (uint)Math.Max(bitrate, 200_000));
            MediaFoundation.SetUInt32(videoOut, PInvoke.MF_MT_INTERLACE_MODE, 2); // MFVideoInterlace_Progressive
            MediaFoundation.SetUInt32(videoOut, PInvoke.MF_MT_MPEG2_PROFILE, (uint)eAVEncH264VProfile.eAVEncH264VProfile_High);
            MediaFoundation.SetPair(videoOut, PInvoke.MF_MT_FRAME_SIZE, (uint)width, (uint)height);
            MediaFoundation.SetPair(videoOut, PInvoke.MF_MT_FRAME_RATE, (uint)fps, 1);
            MediaFoundation.SetPair(videoOut, PInvoke.MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
            uint video;
            writer->AddStream(videoOut, &video);

            videoIn = MediaFoundation.CreateType();
            MediaFoundation.SetGuid(videoIn, PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Video);
            MediaFoundation.SetGuid(videoIn, PInvoke.MF_MT_SUBTYPE, PInvoke.MFVideoFormat_RGB32);
            MediaFoundation.SetUInt32(videoIn, PInvoke.MF_MT_INTERLACE_MODE, 2);
            MediaFoundation.SetPair(videoIn, PInvoke.MF_MT_FRAME_SIZE, (uint)width, (uint)height);
            MediaFoundation.SetPair(videoIn, PInvoke.MF_MT_FRAME_RATE, (uint)fps, 1);
            MediaFoundation.SetPair(videoIn, PInvoke.MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
            // 正步长 = 自上而下。未压缩 RGB 默认是自下而上，不声明的话视频会上下颠倒（0.9.3 之前的问题）。
            MediaFoundation.SetUInt32(videoIn, PInvoke.MF_MT_DEFAULT_STRIDE, (uint)(width * 4));
            writer->SetInputMediaType(video, videoIn, null);

            var audioStream = uint.MaxValue;
            if (audio)
            {
                if (passthroughAudio is not null)
                {
                    writer->AddStream(passthroughAudio, &audioStream);
                    writer->SetInputMediaType(audioStream, passthroughAudio, null);
                }
                else
                {
                    audioOut = MediaFoundation.CreateType();
                    MediaFoundation.SetGuid(audioOut, PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Audio);
                    MediaFoundation.SetGuid(audioOut, PInvoke.MF_MT_SUBTYPE, PInvoke.MFAudioFormat_AAC);
                    MediaFoundation.SetUInt32(audioOut, PInvoke.MF_MT_AUDIO_SAMPLES_PER_SECOND, AudioSampleRate);
                    MediaFoundation.SetUInt32(audioOut, PInvoke.MF_MT_AUDIO_NUM_CHANNELS, AudioChannels);
                    MediaFoundation.SetUInt32(audioOut, PInvoke.MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
                    MediaFoundation.SetUInt32(audioOut, PInvoke.MF_MT_AUDIO_AVG_BYTES_PER_SECOND, 24000); // 192 kbps
                    MediaFoundation.SetUInt32(audioOut, PInvoke.MF_MT_AAC_PAYLOAD_TYPE, 0);
                    writer->AddStream(audioOut, &audioStream);

                    audioIn = MediaFoundation.CreateType();
                    MediaFoundation.SetGuid(audioIn, PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Audio);
                    MediaFoundation.SetGuid(audioIn, PInvoke.MF_MT_SUBTYPE, PInvoke.MFAudioFormat_PCM);
                    MediaFoundation.SetUInt32(audioIn, PInvoke.MF_MT_AUDIO_SAMPLES_PER_SECOND, AudioSampleRate);
                    MediaFoundation.SetUInt32(audioIn, PInvoke.MF_MT_AUDIO_NUM_CHANNELS, AudioChannels);
                    MediaFoundation.SetUInt32(audioIn, PInvoke.MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
                    MediaFoundation.SetUInt32(audioIn, PInvoke.MF_MT_AUDIO_BLOCK_ALIGNMENT, AudioChannels * 2);
                    MediaFoundation.SetUInt32(audioIn, PInvoke.MF_MT_AUDIO_AVG_BYTES_PER_SECOND, AudioSampleRate * AudioChannels * 2);
                    writer->SetInputMediaType(audioStream, audioIn, null);
                }
            }

            writer->BeginWriting();
            var result = new MediaWriter(writer, video, audioStream, width, height);
            writer = null; // 交给 MediaWriter
            transferred = true;
            Log.Info($"MP4 编码：{width}x{height} {fps}fps {bitrate / 1000}kbps，{(hardware ? "允许显卡编码" : "软件编码")}{(audio ? "，含音轨" : "")}");
            return result;
        }
        finally
        {
            MediaFoundation.Release(ref writer);
            MediaFoundation.Release(ref attributes);
            MediaFoundation.Release(ref videoOut);
            MediaFoundation.Release(ref videoIn);
            MediaFoundation.Release(ref audioOut);
            MediaFoundation.Release(ref audioIn);
            if (!transferred) MediaFoundation.Shutdown();
        }
    }

    /// <summary>写一帧 BGRA（自上而下，每行 <c>width × 4</c> 字节）。时间以 100 纳秒为单位，从 0 开始。</summary>
    public void WriteVideo(ReadOnlySpan<byte> bgra, long time, long duration)
    {
        var length = _width * _height * 4;
        if (bgra.Length < length) throw new ArgumentException("视频帧尺寸不匹配", nameof(bgra));
        WriteSample(_video, bgra[..length], time, duration);
    }

    /// <summary>写一段交错的 16 位立体声 PCM（48 kHz）。</summary>
    public void WriteAudio(ReadOnlySpan<short> pcm, long time, long duration)
    {
        if (!HasAudio || pcm.Length == 0) return;
        WriteSample(_audio, System.Runtime.InteropServices.MemoryMarshal.AsBytes(pcm), time, duration);
    }

    /// <summary>原样写入已编码的音频样本（自动运镜重新渲染时沿用原音轨）。</summary>
    internal void WriteAudioSample(IMFSample* sample)
    {
        ObjectDisposedException.ThrowIf(_writer is null || _finished, this);
        if (!HasAudio) return;
        _writer->WriteSample(_audio, sample);
    }

    private void WriteSample(uint stream, ReadOnlySpan<byte> data, long time, long duration)
    {
        ObjectDisposedException.ThrowIf(_writer is null || _finished, this);
        IMFMediaBuffer* buffer = null;
        IMFSample* sample = null;
        try
        {
            PInvoke.MFCreateMemoryBuffer((uint)data.Length, &buffer).ThrowOnFailure();
            byte* target;
            buffer->Lock(&target, null, null);
            try { data.CopyTo(new Span<byte>(target, data.Length)); }
            finally { buffer->Unlock(); }
            buffer->SetCurrentLength((uint)data.Length);
            PInvoke.MFCreateSample(&sample).ThrowOnFailure();
            sample->AddBuffer(buffer);
            sample->SetSampleTime(time);
            sample->SetSampleDuration(Math.Max(1, duration));
            _writer->WriteSample(stream, sample);
        }
        finally
        {
            MediaFoundation.Release(ref sample);
            MediaFoundation.Release(ref buffer);
        }
    }

    /// <summary>写完：补齐文件头里的时长和索引。之后不能再写。</summary>
    public void Finish()
    {
        if (_finished || _writer is null) return;
        _finished = true;
        _writer->Finalize();
    }

    public void Dispose()
    {
        if (_writer is null) return;
        MediaFoundation.Release(ref _writer);
        MediaFoundation.Shutdown();
    }
}
