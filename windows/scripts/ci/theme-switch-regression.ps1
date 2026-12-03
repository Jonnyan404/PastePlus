# 仅用于 CI 的临时数据目录：在卡片栏与晾衣架形态下反复切换全部 6 套主题、跟随系统深浅色与流光玻璃不透明度，
# 检查进程存活、界面响应且日志没有 [ERROR]。
param(
    [Parameter(Mandatory)] [string] $Exe,
    [Parameter(Mandatory)] [string] $Data
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class ThemeInput {
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
    public static void Chord(params byte[] keys) {
        foreach (var key in keys) keybd_event(key, 0, 0, UIntPtr.Zero);
        Array.Reverse(keys);
        foreach (var key in keys) keybd_event(key, 0, 2, UIntPtr.Zero);
    }
    public static void Click(int x, int y) {
        SetCursorPos(x, y); System.Threading.Thread.Sleep(80);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero);
        mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
    public static void Wheel(int x, int y, int delta) {
        SetCursorPos(x, y); System.Threading.Thread.Sleep(60);
        mouse_event(0x0800, 0, 0, unchecked((uint)delta), UIntPtr.Zero);
    }
}
'@

$started = Get-Date
$script:app = $null
$script:win = $null
$script:step = '启动'
$UIA = [System.Windows.Automation.AutomationElement]

function Show-Diagnostics {
    Write-Host '==== 系统事件日志（崩溃 / 无响应） ===='
    Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $started } -ErrorAction SilentlyContinue |
        Where-Object { $_.ProviderName -in 'Application Error', 'Application Hang', 'Windows Error Reporting', '.NET Runtime' } |
        ForEach-Object { "---- $($_.ProviderName) #$($_.Id) $($_.TimeCreated)"; $_.Message }
    Write-Host '==== 应用日志 ===='
    Get-ChildItem (Join-Path $Data 'Logs') -Filter 'pasteplus-*.log' -ErrorAction SilentlyContinue | Get-Content -Raw
}

function Assert-Alive {
    $script:app.Refresh()
    if ($script:app.HasExited) {
        Show-Diagnostics
        throw "「$($script:step)」后 PastePlus 退出，退出代码 $($script:app.ExitCode)"
    }
    if (-not $script:app.Responding) {
        Start-Sleep -Seconds 5
        $script:app.Refresh()
        if (-not $script:app.HasExited -and -not $script:app.Responding) {
            Show-Diagnostics
            throw "「$($script:step)」后 PastePlus 界面线程无响应"
        }
        Assert-Alive
    }
}

function Step([string] $name, [scriptblock] $action) {
    $script:step = $name
    Write-Host "▸ $name"
    & $action
    Assert-Alive
}

function Configure-PanelStyle([string] $style) {
    if (-not (Get-Process PastePlus -ErrorAction SilentlyContinue)) {
        Start-Process $Exe
        Start-Sleep -Seconds 6
    }
    Get-Process PastePlus -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2
    python -I -c @"
import json, sqlite3, sys, time
db = sqlite3.connect(sys.argv[1])
db.execute('CREATE TABLE IF NOT EXISTS settings (id INTEGER PRIMARY KEY CHECK (id = 1), payload BLOB NOT NULL, updated_at REAL NOT NULL)')
row = db.execute('SELECT payload FROM settings WHERE id = 1').fetchone()
data = json.loads(row[0]) if row else {}
data['historyPanelStyle'] = sys.argv[2]
data['autoHidePanels'] = False
db.execute('INSERT OR REPLACE INTO settings(id, payload, updated_at) VALUES(1, ?, ?)', (json.dumps(data).encode(), time.time()))
db.commit()
"@ (Join-Path $Data 'database.sqlite3') $style
    if ($LASTEXITCODE -ne 0) { throw "无法设置历史面板形态 $style" }
    $script:app = Start-Process $Exe -PassThru
    Start-Sleep -Seconds 5
    Assert-Alive
}

function Find-SettingsWindow([int] $timeoutMs = 6000) {
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    $byProcess = New-Object System.Windows.Automation.PropertyCondition($UIA::ProcessIdProperty, $script:app.Id)
    do {
        $windows = $UIA::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $byProcess)
        foreach ($window in $windows) {
            if ($window.Current.Name -match '^PastePlus (设置|Settings)$') { return $window }
        }
        Start-Sleep -Milliseconds 200
    } while ((Get-Date) -lt $deadline)
    return $null
}

function Find-InWindow($window, [string] $pattern, [int] $timeoutMs = 3000, [int] $minWidth = 20) {
    $deadline = (Get-Date).AddMilliseconds($timeoutMs)
    $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
    do {
        $winRect = $window.Current.BoundingRectangle
        foreach ($element in $window.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)) {
            try {
                if ($element.Current.Name -match $pattern) {
                    if ($element.Current.IsOffscreen) { continue }
                    $rect = $element.Current.BoundingRectangle
                    if ([double]::IsNaN($rect.Width) -or $rect.Width -lt $minWidth -or $rect.Height -le 0) { continue }
                    $cx = $rect.X + $rect.Width / 2
                    $cy = $rect.Y + $rect.Height / 2
                    if ($cx -lt $screen.Left -or $cx -gt $screen.Right -or $cy -lt $screen.Top -or $cy -gt $screen.Bottom) { continue }
                    if (-not [double]::IsNaN($winRect.Width) -and $winRect.Height -gt 80) {
                        if ($cy -lt $winRect.Y + 35 -or $cy -gt $winRect.Y + $winRect.Height - 10) { continue }
                    }
                    return $element
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 150
    } while ((Get-Date) -lt $deadline)
    return $null
}

function Click-Element($element) {
    $rect = $element.Current.BoundingRectangle
    $x = [int]($rect.X + $rect.Width / 2)
    $y = [int]($rect.Y + $rect.Height / 2)
    [ThemeInput]::Click($x, $y)
}

function Open-ThemeSettings {
    Start-Process $Exe -ArgumentList '--settings', 'theme'
    Start-Sleep -Seconds 2
    Assert-Alive
    $win = Find-SettingsWindow
    if ($null -eq $win) {
        Show-Diagnostics
        throw '未找到 PastePlus 设置窗口'
    }
    # 把设置窗口挪到屏幕上半区（Y=10..450），避免被底部置顶的 HistoryWindow（Y=475..720）遮挡点击。
    $hwnd = [IntPtr]$win.Current.NativeWindowHandle
    if ($hwnd -ne [IntPtr]::Zero) {
        [void][ThemeInput]::MoveWindow($hwnd, 172, 10, 680, 440, $true)
        Start-Sleep -Milliseconds 300
    }
    $script:win = $win
    return $win
}

function Dump-WindowTree($window) {
    if ($null -eq $window) { return }
    Write-Host "窗口「$($window.Current.Name)」$($window.Current.BoundingRectangle)"
    $window.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) |
        Select-Object -First 80 | ForEach-Object {
            try { Write-Host "  $($_.Current.ControlType.ProgrammaticName) 「$($_.Current.Name)」 offscreen=$($_.Current.IsOffscreen) $($_.Current.BoundingRectangle)" } catch { }
        }
}

function Scroll-Detail($window, [int] $delta) {
    $rect = $window.Current.BoundingRectangle
    $x = [int]($rect.X + $rect.Width * 0.65)
    $y = [int]($rect.Y + $rect.Height * 0.55)
    [ThemeInput]::Wheel($x, $y, $delta)
    Start-Sleep -Milliseconds 250
}

function Click-Theme($window, [string] $pattern, [string] $label) {
    if ($null -eq $window) { $window = Find-SettingsWindow; $script:win = $window }
    $el = Find-InWindow $window $pattern -TimeoutMs 1800 -MinWidth 20
    if ($null -eq $el) {
        Scroll-Detail $window -480
        $el = Find-InWindow $window $pattern -TimeoutMs 1800 -MinWidth 20
    }
    if ($null -eq $el) {
        Scroll-Detail $window 960
        $el = Find-InWindow $window $pattern -TimeoutMs 1800 -MinWidth 20
    }
    if ($null -eq $el) {
        Dump-WindowTree $window
        throw "未找到主题卡片：$label ($pattern)"
    }
    Click-Element $el
    Start-Sleep -Milliseconds 450
    Assert-Alive
}

$themes = @(
    @{ Label = 'Morning Paper'; Pattern = '^晨雾微光$|^Morning Paper$' },
    @{ Label = 'Cyberpunk'; Pattern = '^赛博朋克$|^Cyberpunk$' },
    @{ Label = 'Liquid Glass'; Pattern = '^流光玻璃$|^Liquid Glass$' },
    @{ Label = 'Pixel Pack'; Pattern = '^像素背包$|^Pixel Pack$' },
    @{ Label = 'Brutalism'; Pattern = '^粗野主义$|^Brutalism$' },
    @{ Label = 'Midnight Ink'; Pattern = '^暗夜墨色$|^Midnight Ink$' }
)

try {
    Configure-PanelStyle 'cards'
    $script:win = $null
    Step 'cards：打开主题设置页' { [void](Open-ThemeSettings) }

    for ($round = 1; $round -le 2; $round++) {
        foreach ($theme in $themes) {
            Step "cards 第 $round 轮切换主题：$($theme.Label)" {
                Click-Theme $script:win $theme.Pattern $theme.Label
            }
        }
    }

    Step 'cards：切到流光玻璃并调节不透明度滑块' {
        Click-Theme $script:win '^流光玻璃$|^Liquid Glass$' 'Liquid Glass'
        Scroll-Detail $script:win -720
        $slider = Find-InWindow $script:win '^不透明度$|^Opacity$' -TimeoutMs 2500 -MinWidth 40
        if ($null -eq $slider) { Dump-WindowTree $script:win; throw '流光玻璃未显示不透明度滑块' }
        $rect = $slider.Current.BoundingRectangle
        [ThemeInput]::Click([int]($rect.X + $rect.Width * 0.65), [int]($rect.Y + $rect.Height / 2))
        Start-Sleep -Milliseconds 450
        Assert-Alive
        $reset = Find-InWindow $script:win '^恢复主题原样$|^Reset$' -TimeoutMs 2000 -MinWidth 20
        if ($null -eq $reset) { Dump-WindowTree $script:win; throw '未找到恢复主题原样按钮' }
        Click-Element $reset
        Start-Sleep -Milliseconds 450
        Assert-Alive
    }

    Step 'cards：切换跟随系统深浅色开关并切回暗夜墨色' {
        Scroll-Detail $script:win 720
        $toggle = Find-InWindow $script:win '^跟随系统深浅色$|^Match System Appearance$' -TimeoutMs 2500 -MinWidth 20
        if ($null -eq $toggle) { Dump-WindowTree $script:win; throw '未找到跟随系统深浅色开关' }
        Click-Element $toggle
        Start-Sleep -Milliseconds 450
        Assert-Alive
        Click-Theme $script:win '^粗野主义$|^Brutalism$' 'Brutalism'
        Click-Theme $script:win '^暗夜墨色$|^Midnight Ink$' 'Midnight Ink'
    }

    Configure-PanelStyle 'clothesline'
    Step 'clothesline：打开主题设置页' { [void](Open-ThemeSettings) }
    foreach ($labelPattern in @(
        @('Liquid Glass', '^流光玻璃$|^Liquid Glass$'),
        @('Pixel Pack', '^像素背包$|^Pixel Pack$'),
        @('Brutalism', '^粗野主义$|^Brutalism$'),
        @('Morning Paper', '^晨雾微光$|^Morning Paper$'),
        @('Midnight Ink', '^暗夜墨色$|^Midnight Ink$')
    )) {
        Step "clothesline 切换主题：$($labelPattern[0])" {
            Click-Theme $script:win $labelPattern[1] $labelPattern[0]
        }
    }

    $logs = Get-ChildItem (Join-Path $Data 'Logs') -Filter 'pasteplus-*.log' | Get-Content -Raw
    if ($logs -match '\[ERROR\]') { Show-Diagnostics; throw '主题切换回归期间出现错误' }
    Write-Host '主题切换回归通过：全部 6 套主题、流光玻璃不透明度、跟随系统开关与晾衣架形态切换后进程正常且无错误日志'
}
finally {
    if ($null -ne $script:app -and -not $script:app.HasExited) { Stop-Process -Id $script:app.Id -Force }
    Start-Sleep -Milliseconds 500
    $dbPath = Join-Path $Data 'database.sqlite3'
    if (Test-Path $dbPath) {
        python -I -c @"
import json, sqlite3, sys, time
db = sqlite3.connect(sys.argv[1])
row = db.execute('SELECT payload FROM settings WHERE id = 1').fetchone()
if row:
    data = json.loads(row[0])
    data['historyPanelStyle'] = 'cards'
    data['autoHidePanels'] = True
    data['theme'] = 'system'
    db.execute('INSERT OR REPLACE INTO settings(id, payload, updated_at) VALUES(1, ?, ?)', (json.dumps(data).encode(), time.time()))
    db.commit()
"@ $dbPath
    }
}
