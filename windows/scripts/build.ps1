# 发布一份可直接运行的 PastePlus（不打安装包）。
#   .\scripts\build.ps1               # x64
#   .\scripts\build.ps1 -Arch arm64
param(
    [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$output = Join-Path $root "publish\win-$Arch"

dotnet test (Join-Path $root 'tests\PastePlus.Tests')
if ($LASTEXITCODE -ne 0) { throw '单元测试失败' }

$platform = if ($Arch -eq 'arm64') { 'ARM64' } else { 'x64' }
dotnet publish (Join-Path $root 'src\PastePlus.App') -c Release -r "win-$Arch" "-p:Platform=$platform" -o $output
if ($LASTEXITCODE -ne 0) { throw '发布失败' }

Write-Host "已发布到 $output，运行其中的 PastePlus.exe 即可。"
