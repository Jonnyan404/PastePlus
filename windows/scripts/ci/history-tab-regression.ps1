# 仅用于 CI 的临时数据目录：检查晾衣架连续切换筛选后，原进程仍存活且没有界面 / 查询异常。
param(
    [Parameter(Mandatory)] [string] $Exe,
    [Parameter(Mandatory)] [string] $Data
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TabInput {
    [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    public static uint ForegroundProcess() {
        uint process;
        GetWindowThreadProcessId(GetForegroundWindow(), out process);
        return process;
    }
    public static void Tab(bool reverse) {
        if (reverse) keybd_event(0x10, 0, 0, UIntPtr.Zero);
        keybd_event(0x09, 0, 0, UIntPtr.Zero);
        keybd_event(0x09, 0, 2, UIntPtr.Zero);
        if (reverse) keybd_event(0x10, 0, 2, UIntPtr.Zero);
    }
}
'@

# 更改临时库前必须退出应用，保留其余设置和已有记录。
Get-Process PastePlus -ErrorAction SilentlyContinue | Stop-Process -Force
python -I -c @"
import json, sqlite3, sys, time
db = sqlite3.connect(sys.argv[1])
row = db.execute('SELECT payload FROM settings WHERE id = 1').fetchone()
settings = json.loads(row[0]) if row else {}
settings['historyPanelStyle'] = 'clothesline'
settings['autoHidePanels'] = False
db.execute('INSERT OR REPLACE INTO settings(id, payload, updated_at) VALUES(1, ?, ?)', (json.dumps(settings).encode(), time.time()))
db.commit()
"@ (Join-Path $Data 'database.sqlite3')
if ($LASTEXITCODE -ne 0) { throw '无法准备晾衣架 Tab 回归设置' }

$app = Start-Process $Exe -PassThru
function Assert-PanelAlive {
    $app.Refresh()
    if ($app.HasExited) { throw "连续 Tab 后 PastePlus 退出，退出代码 $($app.ExitCode)" }
    if ([TabInput]::ForegroundProcess() -ne $app.Id) { throw '历史面板未保持键盘焦点，不能确认 Tab 已送达' }
}
function Switch-Filters([int] $count, [int] $delay, [bool] $reverse) {
    for ($index = 0; $index -lt $count; $index++) {
        Assert-PanelAlive
        [TabInput]::Tab($reverse)
        Start-Sleep -Milliseconds $delay
    }
    Start-Sleep -Milliseconds 300
    Assert-PanelAlive
}

try {
    Start-Sleep -Seconds 3
    # 文本与链接有记录，其余分类为空，覆盖空结果来回切换和缓存卡片重复显示。
    [System.Windows.Forms.Clipboard]::SetText('PastePlus Tab regression')
    Start-Sleep -Milliseconds 500
    [System.Windows.Forms.Clipboard]::SetText('https://example.com/pasteplus-tab-regression')
    Start-Sleep -Milliseconds 500
    Start-Process $Exe
    Start-Sleep -Milliseconds 300
    # 入场动画未结束时切换，然后慢速、快速及反向绕过全部六个分类。
    Switch-Filters 12 30 $false
    Switch-Filters 12 200 $false
    Switch-Filters 60 15 $false
    Switch-Filters 24 30 $true
    [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
    Start-Sleep -Milliseconds 300
    Start-Process $Exe
    Start-Sleep -Milliseconds 300
    Switch-Filters 12 30 $false

    $logs = Get-ChildItem (Join-Path $Data 'Logs') -Filter 'pasteplus-*.log' | Get-Content -Raw
    if ($logs -match '\[ERROR\]') { throw "Tab 回归期间出现错误：`n$logs" }
    Write-Host '晾衣架 Tab 回归通过：同一进程完成 120 次 Tab / Shift+Tab，隐藏后重开仍可切换'
}
finally {
    if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
}
