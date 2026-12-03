using Windows.Win32;
using Windows.Win32.Media.MediaFoundation;

namespace PastePlus.Native.Recording;

/// <summary>
/// 读回刚录好的 MP4（Media Foundation Source Reader），给自动运镜重新渲染用：
/// 视频解码成 BGRA（自上而下），音轨保持已编码的 AAC 原样交给写入器。
/// </summary>
internal sealed unsafe class MediaReader : IDisposable
{
    private const uint FirstVideoStream = 0xFFFFFFFC; // MF_SOURCE_READER_FIRST_VIDEO_STREAM
    private const uint FirstAudioStream = 0xFFFFFFFD; // MF_SOURCE_READER_FIRST_AUDIO_STREAM
    private const uint EndOfStream = 0x2;              // MF_SOURCE_READERF_ENDOFSTREAM
    private const uint CurrentMediaTypeChanged = 0x20; // MF_SOURCE_READERF_CURRENTMEDIATYPECHANGED

    private IMFSourceReader* _reader;
    private IMFMediaType* _audioType;
    private int _decodedWidth;
    private int _decodedHeight;
    private int _defaultStride;
    private bool _videoEnded;
    private bool _audioEnded;

    private MediaReader(IMFSourceReader* reader, IMFMediaType* audioType, int width, int height, int stride)
    {
        _reader = reader;
        _audioType = audioType;
        _decodedWidth = width;
        _decodedHeight = height;
        _defaultStride = stride;
        _audioEnded = audioType is null;
    }

    /// <summary>已编码音轨的媒体类型（没有音轨时为 null），写入器按它原样写入。</summary>
    public IMFMediaType* AudioType => _audioType;

    public static MediaReader Open(string path)
    {
        MediaFoundation.Startup();
        var transferred = false;
        IMFAttributes* attributes = null;
        IMFSourceReader* reader = null;
        IMFMediaType* video = null, audio = null;
        try
        {
            PInvoke.MFCreateAttributes(&attributes, 1).ThrowOnFailure();
            var processing = PInvoke.MF_SOURCE_READER_ENABLE_VIDEO_PROCESSING;
            attributes->SetUINT32(&processing, 1); // 让读取器把 H.264 解码结果转换成 RGB32
            PInvoke.MFCreateSourceReaderFromURL(path, attributes, &reader).ThrowOnFailure();

            video = MediaFoundation.CreateType();
            MediaFoundation.SetGuid(video, PInvoke.MF_MT_MAJOR_TYPE, PInvoke.MFMediaType_Video);
            MediaFoundation.SetGuid(video, PInvoke.MF_MT_SUBTYPE, PInvoke.MFVideoFormat_RGB32);
            reader->SetCurrentMediaType(FirstVideoStream, null, video);
            reader->SetStreamSelection(FirstVideoStream, true);
            ReadVideoFormat(reader, out var width, out var height, out var stride);

            try
            {
                reader->GetNativeMediaType(FirstAudioStream, 0, &audio);
                reader->SetStreamSelection(FirstAudioStream, true);
            }
            catch (Exception)
            {
                MediaFoundation.Release(ref audio); // 没有音轨或启用音轨失败
            }
            var result = new MediaReader(reader, audio, width, height, stride);
            reader = null;
            audio = null;
            transferred = true;
            return result;
        }
        finally
        {
            MediaFoundation.Release(ref attributes);
            MediaFoundation.Release(ref reader);
            MediaFoundation.Release(ref video);
            MediaFoundation.Release(ref audio);
            if (!transferred) MediaFoundation.Shutdown();
        }
    }

    private static void ReadVideoFormat(IMFSourceReader* reader, out int width, out int height, out int stride)
    {
        IMFMediaType* current = null;
        try
        {
            reader->GetCurrentMediaType(FirstVideoStream, &current);
            var (w, h) = MediaFoundation.GetPair(current, PInvoke.MF_MT_FRAME_SIZE);
            var strideKey = PInvoke.MF_MT_DEFAULT_STRIDE;
            uint rawStride;
            try { current->GetUINT32(&strideKey, &rawStride); }
            catch (Exception) { rawStride = w * 4; }
            width = (int)w;
            height = (int)h;
            stride = (int)rawStride;
        }
        finally
        {
            MediaFoundation.Release(ref current);
        }
    }

    private void RefreshVideoFormat() => ReadVideoFormat(_reader, out _decodedWidth, out _decodedHeight, out _defaultStride);

    /// <summary>
    /// 读下一帧，左上角 <paramref name="width"/> × <paramref name="height"/> 写进 <paramref name="target"/>（紧凑、自上而下）。
    /// 解码器可能把高度补到 16 的倍数，多出来的行不要。读完返回 false。
    /// </summary>
    public bool ReadVideo(Span<byte> target, int width, int height, out long time)
    {
        time = 0;
        while (!_videoEnded)
        {
            uint flags;
            long timestamp;
            IMFSample* sample = null;
            var result = _reader->ReadSample(FirstVideoStream, 0, null, &flags, &timestamp, &sample);
            result.ThrowOnFailure();
            try
            {
                if ((flags & CurrentMediaTypeChanged) != 0) RefreshVideoFormat();
                if ((flags & EndOfStream) != 0) _videoEnded = true;
                if (sample is null) continue;
                time = timestamp;
                CopyFrame(sample, target, Math.Min(width, _decodedWidth), Math.Min(height, _decodedHeight), width);
                return true;
            }
            finally
            {
                MediaFoundation.Release(ref sample);
            }
        }
        return false;
    }

    /// <summary>读下一个已编码的音频样本（调用方负责释放）；读完返回 null。</summary>
    public IMFSample* ReadAudio(out long time)
    {
        time = long.MaxValue;
        while (!_audioEnded)
        {
            uint flags;
            long timestamp;
            IMFSample* sample = null;
            _reader->ReadSample(FirstAudioStream, 0, null, &flags, &timestamp, &sample).ThrowOnFailure();
            if ((flags & EndOfStream) != 0) _audioEnded = true;
            if (sample is null) continue;
            time = timestamp;
            return sample;
        }
        return null;
    }

    private void CopyFrame(IMFSample* sample, Span<byte> target, int width, int height, int targetWidth)
    {
        if (width <= 0 || height <= 0) return;
        IMFMediaBuffer* buffer = null;
        IMF2DBuffer* buffer2D = null;
        try
        {
            sample->ConvertToContiguousBuffer(&buffer);
            var rowBytes = width * 4;
            var targetStride = targetWidth * 4;
            var iid = typeof(IMF2DBuffer).GUID;
            if (buffer->QueryInterface(&iid, (void**)&buffer2D).Succeeded)
            {
                byte* scanline0;
                int pitch;
                buffer2D->Lock2D(&scanline0, &pitch); // 步长为负时 scanline0 指向最上面一行，照样逐行往下走
                try
                {
                    if (scanline0 is null || Math.Abs((long)pitch) < rowBytes)
                        throw new InvalidOperationException("解码帧步长无效");
                    for (var row = 0; row < height; row++)
                        new ReadOnlySpan<byte>(scanline0 + (long)row * pitch, rowBytes).CopyTo(target.Slice(row * targetStride, rowBytes));
                }
                finally { buffer2D->Unlock2D(); }
            }
            else
            {
                byte* data;
                uint length;
                buffer->Lock(&data, null, &length);
                try
                {
                    var stride = _defaultStride == 0 ? _decodedWidth * 4 : _defaultStride;
                    var absStride = Math.Abs((long)stride);
                    if (data is null || absStride < rowBytes)
                        throw new InvalidOperationException("解码帧步长无效");
                    var requiredLength = stride < 0
                        ? (long)(_decodedHeight - 1) * absStride + rowBytes
                        : (long)(height - 1) * stride + rowBytes;
                    if (requiredLength < 0 || length < (ulong)requiredLength)
                        throw new InvalidOperationException("解码帧缓冲区长度不足");
                    var first = stride < 0 ? data + (long)(_decodedHeight - 1) * -stride : data;
                    for (var row = 0; row < height; row++)
                        new ReadOnlySpan<byte>(first + (long)row * stride, rowBytes).CopyTo(target.Slice(row * targetStride, rowBytes));
                }
                finally { buffer->Unlock(); }
            }
            // 解码后的 RGB32 第四个字节没有意义，统一成不透明。
            for (var row = 0; row < height; row++)
            {
                var line = target.Slice(row * targetStride, rowBytes);
                for (var offset = 3; offset < line.Length; offset += 4) line[offset] = 255;
            }
        }
        finally
        {
            MediaFoundation.Release(ref buffer2D);
            MediaFoundation.Release(ref buffer);
        }
    }

    public void Dispose()
    {
        if (_reader is null) return;
        MediaFoundation.Release(ref _audioType);
        MediaFoundation.Release(ref _reader);
        MediaFoundation.Shutdown();
    }
}
