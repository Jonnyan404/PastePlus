namespace PastePlus.Core.Recording;

// 录屏画面叠加：点击波纹与按键提示，规则移植 mac ScreenRecordClickPulse / ScreenRecordKeyChip /
// ScreenRecordKeyHUDLogic（PastePlusCore/ScreenRecordModels.swift）。只记录点击位置、按键名称和时间，不记录输入的正文。

/// <summary>一次点击的波纹。坐标是选区内的逻辑像素（左上为原点）。</summary>
public readonly record struct RecordingClickPulse(double X, double Y, RecordingMouseButton Button, double StartedAt)
{
    public const double Lifetime = 0.22;

    /// <summary>0…1 的动画进度；已经消失时为 null。</summary>
    public double? Progress(double time)
    {
        var elapsed = time - StartedAt;
        if (elapsed < 0 || elapsed > Lifetime) return null;
        return Math.Clamp(elapsed / Lifetime, 0, 1);
    }

    /// <summary>半径从 25% 长到 100%（最大 22 逻辑像素）。</summary>
    public static double RingRadius(double progress, double maxRadius = 22) => maxRadius * (0.25 + 0.75 * progress);

    /// <summary>不透明度从 0.75 渐隐到 0。</summary>
    public static double RingOpacity(double progress) => Math.Max(0, 0.75 * (1 - progress));
}

/// <summary>按键提示里的一枚标签，显示 1 秒，最后 0.2 秒淡出。</summary>
public readonly record struct RecordingKeyChip(string Label, double StartedAt)
{
    public const double Lifetime = 1.0;
    public const int MaxVisible = 5;

    public double? Opacity(double time)
    {
        var elapsed = time - StartedAt;
        if (elapsed < 0 || elapsed > Lifetime) return null;
        return elapsed < Lifetime - 0.2 ? 1 : Math.Max(0, (Lifetime - elapsed) / 0.2);
    }
}

/// <summary>按键提示的显示规则与布局（mac ScreenRecordKeyHUDLogic）。</summary>
public static class RecordingKeyHud
{
    private const int Escape = 0x1B, Space = 0x20;

    /// <summary>
    /// 只显示有意义的按键：单独的修饰键不显示；Esc、空格（录屏控制键）不显示；
    /// 没有修饰键的可打印字符可能是密码或演示时输入的内容，不显示，只保留回车、Tab、退格、方向键、F1–F24 这类编辑 / 导航键。
    /// </summary>
    public static bool ShouldDisplay(int virtualKey, bool hasMeaningfulModifier)
    {
        if (IsModifier(virtualKey)) return false;
        if (virtualKey is Escape or Space) return false;
        if (hasMeaningfulModifier) return true;
        return virtualKey is 0x0D or 0x09 or 0x08 or 0x2E or (>= 0x21 and <= 0x28) or (>= 0x70 and <= 0x87);
    }

    /// <summary>
    /// 只有 Ctrl、Alt、Win 让普通按键值得显示。单独按住 Shift 打出来的是大写字母和符号（可能就是密码），
    /// 不能因此显示字符；Shift 和这些键一起按、或配合方向键等编辑键时，标签里照样写 Shift。
    /// （mac 原先把 Shift 也算进去，会把密码里的大写字母录进视频，两端一起改掉。）
    /// </summary>
    public static bool HasMeaningfulModifier(bool control, bool alt, bool windows) => control || alt || windows;

    public static bool IsModifier(int virtualKey) => virtualKey is 0x10 or 0x11 or 0x12 or 0x5B or 0x5C or (>= 0xA0 and <= 0xA5) or 0x14;

    /// <summary>Windows 写法的按键名称：修饰键按 Ctrl、Alt、Shift、Win 的顺序，用加号连接（与设置里的快捷键一致）。</summary>
    public static string Label(int virtualKey, bool control, bool alt, bool shift, bool windows)
    {
        var parts = new List<string>(5);
        if (control) parts.Add("Ctrl");
        if (alt) parts.Add("Alt");
        if (shift) parts.Add("Shift");
        if (windows) parts.Add("Win");
        parts.Add(KeyName(virtualKey));
        return string.Join("+", parts);
    }

    public static string KeyName(int virtualKey) => virtualKey switch
    {
        0x0D => "Enter",
        0x09 => "Tab",
        0x08 => "Backspace",
        0x2E => "Delete",
        0x2D => "Insert",
        0x20 => "Space",
        0x1B => "Esc",
        0x25 => "←",
        0x26 => "↑",
        0x27 => "→",
        0x28 => "↓",
        0x21 => "PgUp",
        0x22 => "PgDn",
        0x23 => "End",
        0x24 => "Home",
        >= 0x30 and <= 0x39 => ((char)virtualKey).ToString(),
        >= 0x41 and <= 0x5A => ((char)virtualKey).ToString(),
        >= 0x60 and <= 0x69 => ((char)('0' + virtualKey - 0x60)).ToString(),
        >= 0x70 and <= 0x87 => "F" + (virtualKey - 0x6F),
        0xBA => ";",
        0xBB => "=",
        0xBC => ",",
        0xBD => "-",
        0xBE => ".",
        0xBF => "/",
        0xC0 => "`",
        0xDB => "[",
        0xDC => "\\",
        0xDD => "]",
        0xDE => "'",
        0x6A => "*",
        0x6B => "+",
        0x6D => "-",
        0x6E => ".",
        0x6F => "/",
        _ => "·",
    };

    /// <summary>追加一枚标签：丢掉已消失的，最多保留 5 枚（最早的先出）。</summary>
    public static List<RecordingKeyChip> Append(IReadOnlyList<RecordingKeyChip> chips, string label, double time)
    {
        var trimmed = label.Trim();
        var next = chips.Where(chip => chip.Opacity(time) is not null).ToList();
        if (trimmed.Length == 0) return next;
        next.Add(new(trimmed, time));
        if (next.Count > RecordingKeyChip.MaxVisible) next.RemoveRange(0, next.Count - RecordingKeyChip.MaxVisible);
        return next;
    }

    /// <summary>左下角布局：外边距 12，标签高按选区短边的 6%（18–28），间距 6。均为选区内逻辑像素。</summary>
    public static (double OriginX, double OriginYFromBottom, double ChipHeight, double Spacing) Layout(double selectionWidth, double selectionHeight)
    {
        var shortSide = Math.Min(selectionWidth, selectionHeight);
        return (12, 12, Math.Min(Math.Max(shortSide * 0.06, 18), 28), 6);
    }
}

/// <summary>
/// 录制期间的叠加状态：输入线程写入，采集线程每帧读取当时还在显示的波纹和按键。
/// 同时保留完整历史，开了自动运镜时叠加要在运镜之后再画（波纹跟着镜头走）。
/// </summary>
public sealed class RecordingOverlayState
{
    private const int MaximumHistory = 20_000;
    private readonly Lock _gate = new();
    private readonly List<RecordingClickPulse> _pulses = [];
    private List<RecordingKeyChip> _chips = [];
    private readonly List<RecordingClickPulse> _pulseHistory = [];
    private readonly List<RecordingKeyChip> _chipHistory = [];

    public void AddClick(RecordingClickPulse pulse)
    {
        lock (_gate)
        {
            _pulses.Add(pulse);
            if (_pulses.Count > 32) _pulses.RemoveRange(0, _pulses.Count - 32);
            if (_pulseHistory.Count < MaximumHistory) _pulseHistory.Add(pulse);
        }
    }

    public void AddKey(string label, double time)
    {
        var trimmed = label?.Trim() ?? string.Empty;
        lock (_gate)
        {
            _chips = RecordingKeyHud.Append(_chips, trimmed, time);
            if (trimmed.Length > 0 && _chipHistory.Count < MaximumHistory && _chips.Count > 0)
                _chipHistory.Add(_chips[^1]);
        }
    }

    /// <summary>某一时刻还在显示的波纹（含进度）和按键（含不透明度），顺带清掉已消失的。</summary>
    public (List<(RecordingClickPulse Pulse, double Progress)> Pulses, List<(RecordingKeyChip Chip, double Opacity)> Keys) Snapshot(double time)
    {
        lock (_gate)
        {
            _pulses.RemoveAll(pulse => pulse.Progress(time) is null && pulse.StartedAt < time);
            _chips.RemoveAll(chip => chip.Opacity(time) is null && chip.StartedAt < time);
            return (Active(_pulses, time), Visible(_chips, time));
        }
    }

    public (IReadOnlyList<RecordingClickPulse> Pulses, IReadOnlyList<RecordingKeyChip> Keys) History()
    {
        lock (_gate) return ([.. _pulseHistory], [.. _chipHistory]);
    }

    public static List<(RecordingClickPulse Pulse, double Progress)> Active(IEnumerable<RecordingClickPulse> pulses, double time)
    {
        if (!double.IsFinite(time)) return [];
        if (pulses is IReadOnlyList<RecordingClickPulse> list)
        {
            if (list.Count == 0) return [];
            var start = LowerBoundPulses(list, time - RecordingClickPulse.Lifetime - 1e-9);
            var end = UpperBoundPulses(list, time);
            if (end <= start) return [];
            var result = new List<(RecordingClickPulse Pulse, double Progress)>(end - start);
            for (var index = start; index < end; index++)
            {
                var pulse = list[index];
                if (pulse.Progress(time) is { } progress) result.Add((pulse, progress));
            }
            return result;
        }
        return [.. pulses.Select(pulse => (pulse, pulse.Progress(time))).Where(item => item.Item2 is not null).Select(item => (item.pulse, item.Item2!.Value))];
    }

    public static List<(RecordingKeyChip Chip, double Opacity)> Visible(IEnumerable<RecordingKeyChip> chips, double time) =>
        [.. chips.Select(chip => (chip, chip.Opacity(time))).Where(item => item.Item2 is not null).Select(item => (item.chip, item.Item2!.Value))];

    /// <summary>
    /// 按完整历史还原某一时刻的按键提示：每次按键时的“当时可见的最后 5 枚”与录制时屏幕上看到的一致。
    /// </summary>
    public static List<(RecordingKeyChip Chip, double Opacity)> VisibleFromHistory(IReadOnlyList<RecordingKeyChip> history, double time)
    {
        if (history.Count == 0 || !double.IsFinite(time)) return [];
        var start = LowerBoundChips(history, time - RecordingKeyChip.Lifetime - 1e-9);
        var end = UpperBoundChips(history, time);
        if (end <= start) return [];
        var first = Math.Max(start, end - RecordingKeyChip.MaxVisible);
        var result = new List<(RecordingKeyChip Chip, double Opacity)>(end - first);
        for (var index = first; index < end; index++)
        {
            var chip = history[index];
            if (chip.Opacity(time) is { } opacity) result.Add((chip, opacity));
        }
        return result;
    }

    private static int LowerBoundPulses(IReadOnlyList<RecordingClickPulse> items, double time)
    {
        int low = 0, high = items.Count;
        while (low < high)
        {
            var mid = low + ((high - low) >> 1);
            if (items[mid].StartedAt < time) low = mid + 1; else high = mid;
        }
        return low;
    }

    private static int UpperBoundPulses(IReadOnlyList<RecordingClickPulse> items, double time)
    {
        int low = 0, high = items.Count;
        while (low < high)
        {
            var mid = low + ((high - low) >> 1);
            if (items[mid].StartedAt <= time) low = mid + 1; else high = mid;
        }
        return low;
    }

    private static int LowerBoundChips(IReadOnlyList<RecordingKeyChip> items, double time)
    {
        int low = 0, high = items.Count;
        while (low < high)
        {
            var mid = low + ((high - low) >> 1);
            if (items[mid].StartedAt < time) low = mid + 1; else high = mid;
        }
        return low;
    }

    private static int UpperBoundChips(IReadOnlyList<RecordingKeyChip> items, double time)
    {
        int low = 0, high = items.Count;
        while (low < high)
        {
            var mid = low + ((high - low) >> 1);
            if (items[mid].StartedAt <= time) low = mid + 1; else high = mid;
        }
        return low;
    }
}
