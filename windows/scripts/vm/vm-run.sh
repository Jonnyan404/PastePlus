#!/bin/zsh
# 同步代码、编译 ARM64 Debug、重启虚拟机里的 PastePlus，输出编译错误、进程状态、日志末尾和崩溃事件。
S=${0:A:h}
$S/vm-sync.sh >/dev/null || exit 1
$S/vm.sh <<'PS'
Get-Process PastePlus -ErrorAction SilentlyContinue | Stop-Process -Force
cd C:\dev\PastePlus\windows
$out = dotnet build src\PastePlus.App -c Debug -p:Platform=ARM64 -r win-arm64 2>&1
$errs = $out | Select-String -Pattern ' error ' | Select -Unique -First 15
if ($errs) { $errs; 'BUILD FAILED'; exit 1 }
$start = Get-Date
$exe='C:\dev\PastePlus\windows\src\PastePlus.App\bin\ARM64\Debug\net10.0-windows10.0.19041.0\win-arm64\PastePlus.exe'
$p = Start-Process $exe -PassThru
Start-Sleep 7
'alive: ' + (-not $p.HasExited)
$log = Get-ChildItem "$env:LOCALAPPDATA\PastePlusData\Logs" -ErrorAction SilentlyContinue | Sort LastWriteTime | Select -Last 1
if ($log) { Get-Content $log.FullName -Tail 25 }
Get-WinEvent -FilterHashtable @{LogName='Application'; StartTime=$start} -ErrorAction SilentlyContinue | ? { $_.Message -like '*PastePlus*' } | Select -First 2 | % { $_.ProviderName + ': ' + $_.Message.Substring(0, [Math]::Min(1500, $_.Message.Length)) }
PS
