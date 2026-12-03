namespace PastePlus.Core.Recording;

/// <summary>
/// 把系统声音和麦克风混成一条立体声轨（48 kHz，交错的 float），按录屏时钟对齐。
/// </summary>
/// <remarks>
/// <para>mac 先录两条 AAC 再混成一条（很多播放器、浏览器、聊天软件只播第一条音轨）；这里录制时直接混好，省掉导出时的二次处理。</para>
/// <para>每个声源带着“这一包第一个采样在时间轴上的位置”推进来（由采集时的 QPC 时间换算）。
/// 系统声音在没有任何程序发声时系统根本不给数据，所以混音只等到“现在减去 <c>latency</c>”，
/// 到那时还没来数据的声源按静音处理；晚到的数据已经过时，直接丢掉，声音和画面始终对得上。</para>
/// </remarks>
public sealed class AudioMixer
{
    public const int SampleRate = 48000;
    public const int Channels = 2;

    private readonly Source[] _sources;
    private readonly long _latency;
    private readonly Lock _gate = new();
    private long _writtenFrames;

    public AudioMixer(int sourceCount, TimeSpan? latency = null)
    {
        if (sourceCount < 1) throw new ArgumentOutOfRangeException(nameof(sourceCount));
        _sources = [.. Enumerable.Range(0, sourceCount).Select(_ => new Source())];
        _latency = (long)Math.Round((latency ?? TimeSpan.FromMilliseconds(150)).TotalSeconds * SampleRate);
    }

    /// <summary>已经交给编码器的帧数（一帧 = 左右声道各一个采样）。</summary>
    public long WrittenFrames
    {
        get { lock (_gate) return _writtenFrames; }
    }

    /// <summary>
    /// 声源 <paramref name="source"/> 推入一包交错立体声采样，第一个采样位于时间轴第 <paramref name="startFrame"/> 帧。
    /// 与上一包之间的空隙补静音，和已经写出的部分重叠的采样丢掉。
    /// </summary>
    public void Push(int source, ReadOnlySpan<float> interleaved, long startFrame)
    {
        var frames = interleaved.Length / Channels;
        if (frames == 0) return;
        lock (_gate)
        {
            var buffer = _sources[source];
            // 连续的包会有几帧的时间戳抖动：差得不多就当作紧接着上一包，避免为一两帧的误差插静音或丢数据。
            if (buffer.Count > 0 && Math.Abs(startFrame - buffer.End) <= SampleRate / 100) startFrame = buffer.End;
            var floor = Math.Max(_writtenFrames, buffer.End);
            var skip = startFrame < floor ? floor - startFrame : 0;
            if (skip >= frames) return;
            var begin = startFrame + skip;
            if (buffer.Count > 0 && begin > buffer.End)
            {
                // 两包之间没有数据（系统没出声）：补静音。差得离谱（时钟跳变）就从这一包重新开始。
                var gap = begin - buffer.End;
                if (gap > SampleRate * 5) buffer.Reset();
                else buffer.AppendSilence((int)gap);
            }
            // 缓冲区为空时不必补静音：混音时这一包之前的位置本来就当静音。
            buffer.Append(interleaved[(int)(skip * Channels)..], begin);
        }
    }

    /// <summary>
    /// 混出截至 <paramref name="nowFrame"/> − 延迟 的声音写进 <paramref name="output"/>，返回写了多少帧。
    /// <paramref name="flush"/> 为 true 时（停止录制）不再等待，把到 <paramref name="nowFrame"/> 为止的都混出来。
    /// </summary>
    public int Read(long nowFrame, Span<float> output, bool flush = false)
    {
        lock (_gate)
        {
            var limit = flush ? nowFrame : nowFrame - _latency;
            var count = (int)Math.Clamp(limit - _writtenFrames, 0, output.Length / Channels);
            if (count == 0) return 0;
            var mix = output[..(count * Channels)];
            mix.Clear();
            foreach (var source in _sources) source.MixInto(mix, _writtenFrames);
            for (var index = 0; index < mix.Length; index++) mix[index] = SoftClip(mix[index]);
            _writtenFrames += count;
            foreach (var source in _sources) source.Discard(_writtenFrames);
            return count;
        }
    }

    /// <summary>两路叠加可能超过满幅：0.9 以内原样，超过的部分平滑压进 1 以内，不会削波爆音。</summary>
    internal static float SoftClip(float value)
    {
        if (!float.IsFinite(value)) return float.IsNaN(value) ? 0f : Math.Sign(value);
        var magnitude = Math.Abs(value);
        if (magnitude <= 0.9f) return value;
        var excess = magnitude - 0.9f;
        var compressed = 0.9f + 0.1f * (excess / (excess + 0.1f));
        return value < 0 ? -compressed : compressed;
    }

    /// <summary>一个声源的待混音数据：从时间轴第 <see cref="Start"/> 帧开始的连续采样。</summary>
    private sealed class Source
    {
        private float[] _samples = new float[SampleRate * Channels];

        public long Start { get; private set; }

        /// <summary>还没混出去的帧数。</summary>
        public int Count { get; private set; }

        public long End => Start + Count;

        public void Append(ReadOnlySpan<float> interleaved, long startFrame)
        {
            if (Count == 0) Start = startFrame;
            var frames = interleaved.Length / Channels;
            Ensure(Count + frames);
            interleaved[..(frames * Channels)].CopyTo(_samples.AsSpan(Count * Channels));
            Count += frames;
        }

        public void AppendSilence(int frames)
        {
            if (frames <= 0) return;
            Ensure(Count + frames);
            _samples.AsSpan(Count * Channels, frames * Channels).Clear();
            Count += frames;
        }

        public void Reset() => Count = 0;

        public void MixInto(Span<float> output, long fromFrame)
        {
            var frames = output.Length / Channels;
            for (var frame = 0; frame < frames; frame++)
            {
                var position = fromFrame + frame - Start;
                if (position < 0 || position >= Count) continue;
                output[frame * 2] += _samples[position * 2];
                output[frame * 2 + 1] += _samples[position * 2 + 1];
            }
        }

        /// <summary>丢掉已经写出的部分。</summary>
        public void Discard(long beforeFrame)
        {
            var drop = (int)Math.Clamp(beforeFrame - Start, 0, Count);
            if (drop == 0) return;
            _samples.AsSpan(drop * Channels, (Count - drop) * Channels).CopyTo(_samples);
            Count -= drop;
            Start += drop;
        }

        private void Ensure(int frames)
        {
            if (frames * Channels <= _samples.Length) return;
            Array.Resize(ref _samples, Math.Max(frames * Channels, _samples.Length * 2));
        }
    }
}

/// <summary>线性插值重采样到 48 kHz 立体声（系统不能直接给出 48 kHz 时用；声道多于两个时取前两个）。</summary>
public sealed class AudioResampler
{
    private readonly int _inputChannels;
    private readonly double _step;
    private double _position;
    private float _lastLeft;
    private float _lastRight;
    private bool _primed;

    public AudioResampler(int inputRate, int inputChannels)
    {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(inputRate);
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(inputChannels);
        _inputChannels = inputChannels;
        _step = inputRate / (double)AudioMixer.SampleRate;
    }

    /// <summary>把一包输入转换成 48 kHz 交错立体声，追加到 <paramref name="output"/>。</summary>
    public void Process(ReadOnlySpan<float> input, List<float> output)
    {
        var frames = input.Length / _inputChannels;
        for (var frame = 0; frame < frames; frame++)
        {
            var left = input[frame * _inputChannels];
            var right = _inputChannels > 1 ? input[frame * _inputChannels + 1] : left;
            if (!_primed)
            {
                _lastLeft = left;
                _lastRight = right;
                _primed = true;
                continue;
            }
            // 在上一个输入采样和这一个之间插出所有落在其间的输出采样。
            while (_position <= 1)
            {
                var t = (float)_position;
                output.Add(_lastLeft + (left - _lastLeft) * t);
                output.Add(_lastRight + (right - _lastRight) * t);
                _position += _step;
            }
            _position -= 1;
            _lastLeft = left;
            _lastRight = right;
        }
    }
}
