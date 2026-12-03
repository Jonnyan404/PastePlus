# 构建并发布一个 Windows 版本：打包 → 签名索引 → 上传到更新服务器。
#
# 前置条件见 windows/README.md 的“发布新版本”一节：
#   - 已安装 vpk（版本与 Directory.Packages.props 里的 Velopack 一致）
#   - Ed25519 私钥在 $env:PASTEPLUS_FEED_KEY（默认 %USERPROFILE%\.pasteplus\feed-ed25519.key）
#   - 已写好 docs\release-notes\windows\<版本>.html
#   - 若未传 -NoUpload，需设置环境变量 PASTEPLUS_UPDATE_SSH_HOST 和 PASTEPLUS_UPDATE_SSH_PATH
#
#   .\scripts\release.ps1             # 发布 VERSION 文件里的版本
#   .\scripts\release.ps1 -NoUpload   # 只在本地打包，不上传
param(
    [switch] $NoUpload,
    [ValidateSet('x64', 'arm64')] [string] $Arch = 'x64'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$version = (Get-Content (Join-Path $root 'VERSION') -Raw).Trim()
$channel = if ($Arch -eq 'arm64') { 'win-arm64' } else { 'win' }
$feedUrl = if ($env:PASTEPLUS_UPDATE_URL) { $env:PASTEPLUS_UPDATE_URL } else { 'https://akang.store/pasteplus/updates/windows/' }
$sshHost = $env:PASTEPLUS_UPDATE_SSH_HOST
$sshPath = $env:PASTEPLUS_UPDATE_SSH_PATH
$keyFile = if ($env:PASTEPLUS_FEED_KEY) { $env:PASTEPLUS_FEED_KEY } else { Join-Path $env:USERPROFILE '.pasteplus\feed-ed25519.key' }
$publish = Join-Path $root "publish\win-$Arch"
$releases = Join-Path $root "releases\$channel"
$platform = if ($Arch -eq 'arm64') { 'ARM64' } else { 'x64' }

function Invoke-Checked([scriptblock] $command, [string] $what) {
    & $command
    if ($LASTEXITCODE -ne 0) { throw "$what 失败（退出码 $LASTEXITCODE）" }
}

# 1. 检查前置条件
if (-not $NoUpload -and ([string]::IsNullOrWhiteSpace($sshHost) -or [string]::IsNullOrWhiteSpace($sshPath))) {
    throw '未传 -NoUpload 时必须设置 PASTEPLUS_UPDATE_SSH_HOST 和 PASTEPLUS_UPDATE_SSH_PATH'
}
$notesHtml = Join-Path $root "..\docs\release-notes\windows\$version.html"
if (-not (Test-Path $notesHtml)) { throw "缺少版本说明 $notesHtml" }
if (-not (Test-Path $keyFile)) { throw "找不到 Ed25519 私钥 $keyFile" }
if (-not (Get-Command vpk -ErrorAction SilentlyContinue)) { throw '未安装 vpk：dotnet tool install -g vpk --version <Velopack 版本>' }

# 2. 测试并发布
Invoke-Checked { dotnet test (Join-Path $root 'tests\PastePlus.Tests') } '单元测试'
if (Test-Path $publish) { Remove-Item $publish -Recurse -Force }
Invoke-Checked { dotnet publish (Join-Path $root 'src\PastePlus.App') -c Release -r "win-$Arch" "-p:Platform=$platform" -o $publish } '发布'

# 3. 版本说明：HTML（应用内展示规则见 AGENTS.md）转成 vpk 需要的 Markdown
$html = Get-Content $notesHtml -Raw -Encoding UTF8
$markdown = $html -replace '(?s)<h3>(.*?)</h3>', "`n### `$1`n" -replace '(?s)<li>(.*?)</li>', "- `$1" -replace '<[^>]+>', '' -replace "(`r?`n){3,}", "`n`n"
$notesFile = Join-Path $env:TEMP "pasteplus-$version-notes.md"
Set-Content $notesFile $markdown.Trim() -Encoding UTF8

# 4. 先下载服务器上的最新版本，vpk 才能生成增量包
New-Item $releases -ItemType Directory -Force | Out-Null
vpk download http --url $feedUrl --channel $channel --outputDir $releases
if ($LASTEXITCODE -ne 0) { Write-Warning '没有下载到上一个版本（首次发布时正常），本次只生成全量包。' }

# 5. 打包；配置了代码签名证书时用 signtool 签名安装程序和主程序
$packArgs = @(
    'pack', '--packId', 'PastePlus', '--packVersion', $version, '--packTitle', 'PastePlus',
    '--packDir', $publish, '--mainExe', 'PastePlus.exe', '--icon', (Join-Path $root 'src\PastePlus.App\Assets\PastePlus.ico'),
    '--releaseNotes', $notesFile, '--outputDir', $releases, '--runtime', "win-$Arch", '--channel', $channel
)
if ($env:PASTEPLUS_SIGN_PARAMS) { $packArgs += @('--signParams', $env:PASTEPLUS_SIGN_PARAMS) }
Invoke-Checked { vpk @packArgs } 'vpk 打包'

# 6. 给更新索引签名
$feed = Join-Path $releases "releases.$channel.json"
Invoke-Checked { dotnet run --project (Join-Path $root 'tools\PastePlus.FeedSigner') -- sign $keyFile $feed } '索引签名'
Invoke-Checked { dotnet run --project (Join-Path $root 'tools\PastePlus.FeedSigner') -- verify $feed } '索引验签'

if ($NoUpload) {
    Write-Host "已在 $releases 生成安装包和更新文件（未上传）。"
    return
}

# 7. 上传：先传安装包，再传签名，最后传索引，避免客户端读到尚未就绪的版本。
#    静态目录只能通过 sudo 写入，所以先 scp 到临时目录，再在服务器上 sudo install。
Invoke-Checked { ssh -o BatchMode=yes $sshHost "sudo install -d -m 755 '$sshPath'" } '创建更新目录'
$files = Get-ChildItem $releases -File | Where-Object { $_.Name -notin @("releases.$channel.json", "releases.$channel.json.sig") }
foreach ($file in @($files) + @(Get-Item "$feed.sig") + @(Get-Item $feed)) {
    Write-Host "上传 $($file.Name)"
    $temporary = "/tmp/pasteplus-upload-$($file.Name)"
    Invoke-Checked { scp -q -o BatchMode=yes $file.FullName "${sshHost}:$temporary" } "上传 $($file.Name)"
    Invoke-Checked { ssh -o BatchMode=yes $sshHost "sudo install -m 644 '$temporary' '$sshPath/$($file.Name)' && rm -f '$temporary'" } "安装 $($file.Name)"
}
Write-Host "PastePlus $version 已发布到 $feedUrl"
