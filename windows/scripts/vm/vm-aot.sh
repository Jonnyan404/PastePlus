#!/bin/zsh
# 同步代码、发布 ARM64 Native AOT 版并启动，输出 AOT 警告、进程状态和临时诊断文件。
S=${0:A:h}
$S/vm-sync.sh >/dev/null || exit 1
$S/vm.sh <<'PS'
Get-Process PastePlus -ErrorAction SilentlyContinue | Stop-Process -Force
cd C:\dev\PastePlus\windows
$out = dotnet publish src\PastePlus.App -c Release -r win-arm64 -o publish\win-arm64 2>&1
$errs = $out | Select-String -Pattern ' error |warning IL|warning CS' | Select -Unique -First 15
if ($errs) { $errs }
if ($LASTEXITCODE -ne 0) { 'PUBLISH FAILED'; exit 1 }
Remove-Item "$env:USERPROFILE\pp-diag.txt" -ErrorAction SilentlyContinue
$p = Start-Process C:\dev\PastePlus\windows\publish\win-arm64\PastePlus.exe -PassThru
Start-Sleep 6
'alive: ' + (-not $p.HasExited)
Get-Content "$env:USERPROFILE\pp-diag.txt" -ErrorAction SilentlyContinue | Select -Last 40
PS
