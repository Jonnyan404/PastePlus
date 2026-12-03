using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using PastePlus.Core.Recording;
using PastePlus.Core.Settings;
using PastePlus.Native.Windowing;
using static PastePlus.App.Views.PanelControls;

namespace PastePlus.App.Views;

/// <summary>
/// 设置 › 录屏（mac SettingsPanelView 的 recording 分区）：录制参数、保存、画面叠加、声音、自动运镜。
/// 录屏面板（截图工具条上的录屏按钮）读写的是同一份设置，两边改了都会记住。
/// </summary>
public sealed partial class SettingsWindow
{
    private void BuildRecording(StackPanel page)
    {
        var current = _settings.Current.Recording;
        void Save(Func<RecordingPreferences, RecordingPreferences> change) => _settings.Update(s => s with { Recording = change(s.Recording) });

        var duration = Number(current.Duration, 1, 1_800);
        duration.ValueChanged += (_, _) => { if (double.IsFinite(duration.Value)) Save(r => r with { Duration = (int)Math.Clamp(duration.Value, 1, 1_800) }); };
        var estimate = Label("", 11, _palette.TextMuted, FontWeights.Medium);
        estimate.TextWrapping = TextWrapping.Wrap;
        void RefreshEstimate()
        {
            // 按主屏全屏录制估算（mac ScreenRecordStorageEstimate）：MP4 是成品大小，GIF 是录制时的临时帧。
            var screen = Microsoft.UI.Windowing.DisplayArea.Primary.OuterBounds;
            var r = _settings.Current.Recording;
            var (bytes, gif) = RecordingQuality.Estimate(r.Duration, r.Fps, r.Gif, r.HighQuality, screen.Width, screen.Height);
            estimate.Text = L(
                $"全屏录制约占用 {RecordingQuality.FormatBytes(bytes)}{(gif ? "（录制时的临时文件，导出的 GIF 会小得多）" : "")}。"
                    + (bytes >= RecordingQuality.LargeEstimateBytes ? "文件较大，可以缩短时长、降低帧率或改用低画质。" : ""),
                $"Full-screen recording uses ~{RecordingQuality.FormatBytes(bytes)}{(gif ? " (temporary frames while recording; exported GIF is much smaller)" : "")}."
                    + (bytes >= RecordingQuality.LargeEstimateBytes ? " Large file — consider a shorter duration, lower FPS, or Low quality." : ""));
            estimate.Foreground = Palette.Brush(bytes >= RecordingQuality.LargeEstimateBytes ? _palette.Warning : _palette.TextMuted);
        }
        duration.ValueChanged += (_, _) => RefreshEstimate();
        var fps = Dropdown([.. RecordingQuality.FrameRates.Select(rate => $"{rate} fps")], Array.IndexOf(RecordingQuality.FrameRates, RecordingQuality.ClampFps(current.Fps)),
            index => { Save(r => r with { Fps = RecordingQuality.FrameRates[index] }); RefreshEstimate(); });
        var format = Segmented(["MP4", "GIF"], current.Gif ? 1 : 0, index => { Save(r => r with { Gif = index == 1 }); RefreshEstimate(); });
        var quality = Segmented([L("高", "High"), L("低", "Low")], current.HighQuality ? 0 : 1, index => { Save(r => r with { HighQuality = index == 0 }); RefreshEstimate(); });
        RefreshEstimate();
        var parameters = Group(L("录制参数", "Recording"), null,
            Row(L("默认时长（秒）", "Default Duration (s)"), L("录到这个时长自动停止，也可以随时按停止或空格提前结束。", "Stops automatically at this limit, or press Stop / Space anytime to finish early."), duration),
            Row(L("默认帧率", "Default Frame Rate"), L("GIF 最多 15 帧。", "GIF is capped at 15 fps."), fps),
            Row(L("默认格式", "Default Format"), null, format),
            Row(L("画质", "Quality"), L("高：最长边 3840，码率更高；低：最长边 1920，文件更小。", "High: up to 3840px, higher bitrate; Low: up to 1920px, smaller file."), quality));
        parameters.Children.Add(estimate);
        estimate.Margin = new Thickness(4, 0, 4, 0);
        page.Children.Add(parameters);

        var directory = Label(DirectoryLabel(current.Directory), 11, _palette.TextMuted, FontWeights.Medium);
        directory.TextTrimming = TextTrimming.CharacterEllipsis;
        directory.MaxWidth = 220;
        var change = ActionButton(L("更改…", "Change…"), accent: false, () =>
        {
            var start = _settings.Current.Recording.Directory is { Length: > 0 } saved ? saved : DownloadsFolder();
            if (FolderDialog.Choose(Hwnd, L("选择录屏保存位置", "Choose Recording Save Folder"), start, L("保存到这里", "Save Here")) is not { } picked) return;
            Save(r => r with { Directory = picked });
            directory.Text = DirectoryLabel(picked);
        });
        var location = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        location.Children.Add(directory);
        location.Children.Add(change);
        page.Children.Add(Group(L("保存", "Output"), null,
            Row(L("保存位置", "Save Folder"), L("不询问时录完直接保存到这里。", "Recordings save here directly when prompt is off."), location),
            Row(L("每次询问保存位置", "Always Ask"), null, Toggle(current.AskOutputPath, on => Save(r => r with { AskOutputPath = on })))));

        page.Children.Add(Group(L("画面叠加", "Overlays"), null,
            Row(L("开始前倒计时", "Countdown Before Recording"), L("3、2、1 之后开始录制，倒计时不会录进视频。", "Counts 3-2-1 before capture starts; not included in the video."), Toggle(current.Countdown, on => Save(r => r with { Countdown = on }))),
            Row(L("显示光标", "Show Cursor"), null, Toggle(current.Cursor, on => Save(r => r with { Cursor = on }))),
            Row(L("点击效果", "Click Effects"), L("点击处显示一圈波纹：左键实线、右键虚线。", "Shows a ripple on click: solid for left-click, dashed for right-click."), Toggle(current.Clicks, on => Save(r => r with { Clicks = on }))),
            Row(L("按键显示", "Keystroke Overlay"), L("左下角显示快捷键和回车、方向键等编辑键，不显示输入的文字。", "Shows shortcuts and editing keys at bottom-left; hides typed text."), Toggle(current.Keys, on => Save(r => r with { Keys = on })))));

        page.Children.Add(Group(L("声音", "Audio"), L("声音只录进 MP4，GIF 没有声音。同时打开时会混成一条音轨。", "Audio is recorded to MP4 only (not GIF). Both sources mix into a single track."),
            Row(L("录制系统声音", "System Audio"), L("把电脑正在播放的声音录进视频。", "Captures audio playing on your PC."), Toggle(current.SystemAudio, on => Save(r => r with { SystemAudio = on }))),
            Row(L("录制麦克风", "Microphone"), L("需要在 Windows 设置 › 隐私和安全性 › 麦克风 中允许桌面应用访问。", "Allow desktop apps in Windows Settings › Privacy & security › Microphone."), Toggle(current.Microphone, on => Save(r => r with { Microphone = on })))));

        var intensity = Segmented([L("远", "Subtle"), L("标准", "Normal"), L("近", "Close")], Math.Clamp(current.Intensity, 0, 2), index => Save(r => r with { Intensity = index }));
        var sensitivity = Segmented([L("低", "Low"), L("标准", "Normal"), L("高", "High")], Math.Clamp(current.Sensitivity, 0, 2), index => Save(r => r with { Sensitivity = index }));
        var intensityRow = Row(L("镜头", "Zoom"), L("远：最多放大 1.5 倍；近：最多放大 2.2 倍。", "Subtle: up to 1.5×; Close: up to 2.2×."), intensity);
        var sensitivityRow = Row(L("灵敏度", "Sensitivity"), L("高：停止操作后更快拉远镜头；低：镜头停留更久。", "High: zooms out faster when idle; Low: holds focus longer."), sensitivity);
        void SyncZoom(bool on)
        {
            foreach (var row in new[] { intensityRow, sensitivityRow })
            {
                row.Opacity = on ? 1 : 0.56;
                row.IsHitTestVisible = on;
            }
        }
        SyncZoom(current.AutoZoom);
        page.Children.Add(Group(L("自动运镜", "Auto-Zoom"), null,
            Row(L("自动运镜", "Auto-Zoom"), L("录完按点击位置自动推拉、平移镜头，仅对 MP4 生效。", "Automatically zooms and pans around clicks after recording (MP4 only)."), Toggle(current.AutoZoom, on => { Save(r => r with { AutoZoom = on }); SyncZoom(on); })),
            intensityRow,
            sensitivityRow));
    }

    private static string DownloadsFolder()
    {
        try
        {
            var downloads = Windows.Storage.UserDataPaths.GetDefault().Downloads;
            if (!string.IsNullOrWhiteSpace(downloads)) return downloads;
        }
        catch { }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    private static string DirectoryLabel(string directory) => directory.Length > 0 ? directory : DownloadsFolder();

    /// <summary>下拉选择（mac 设置里的 Picker）：超过 4 个选项时代替分段选择；按钮上显示当前值。</summary>
    private Button Dropdown(string[] titles, int selected, Action<int> changed)
    {
        selected = Math.Clamp(selected, 0, titles.Length - 1);
        var text = Label(titles[selected], 12, _palette.TextPrimary, FontWeights.SemiBold);
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        content.Children.Add(text);
        content.Children.Add(Glyph(Icons.ChevronDown, 9, _palette.TextMuted));
        var button = ActionButton("", accent: false, () => { });
        button.Content = content;
        var menu = new MenuFlyout();
        for (var index = 0; index < titles.Length; index++)
        {
            var option = index;
            var item = new ToggleMenuFlyoutItem { Text = titles[index], IsChecked = index == selected };
            item.Click += (_, _) =>
            {
                selected = option;
                text.Text = titles[option];
                for (var other = 0; other < menu.Items.Count; other++)
                    if (menu.Items[other] is ToggleMenuFlyoutItem toggle) toggle.IsChecked = other == option;
                changed(option);
            };
            menu.Items.Add(item);
        }
        button.Flyout = menu;
        return button;
    }
}
