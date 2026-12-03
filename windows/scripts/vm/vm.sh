#!/bin/zsh
# 在 Parallels 虚拟机 "Windows 11" 里以登录用户身份运行 PowerShell（参数或 stdin），输出 UTF-8。
# 脚本经由共享的 ~/Downloads 传进去，避免 prlctl 的引号转义问题。
f=~/Downloads/PastePlus-win-sync/run-$$.ps1
mkdir -p ~/Downloads/PastePlus-win-sync
{ printf '\xef\xbb\xbf'
  echo '[Console]::OutputEncoding=[Text.Encoding]::UTF8; $env:Path="C:\Program Files\dotnet;"+$env:Path; $env:DOTNET_CLI_TELEMETRY_OPTOUT="1"; $env:DOTNET_NOLOGO="1"'
  if [ $# -gt 0 ]; then echo "$*"; else cat; fi; } > $f
prlctl exec "Windows 11" --current-user powershell -NoProfile -ExecutionPolicy Bypass -File "Z:\\Downloads\\PastePlus-win-sync\\run-$$.ps1"
rc=$?; rm -f $f; exit $rc
