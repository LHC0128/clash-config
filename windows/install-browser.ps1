#Requires -Version 5.1
<#
.SYNOPSIS
  安装「专用浏览器」：复制启动器到本机用户目录、选择隧道/Clash 模式、创建桌面快捷方式。
.DESCRIPTION
  只复制程序文件与配置，不复制任何浏览器 profile / Cookie / 历史。
  代理模式：
    tunnel = 浏览器 -> SSH 127.0.0.1:1081 -> VPS Xray socks 1080（默认；需要先 setup-ssh-tunnel.ps1 并让 VPS 接受公钥）
    clash  = 浏览器 -> Clash 混合口 127.0.0.1:7897（没有 SSH 条件时的回退）
    auto   = 先测 SSH 别名（默认 clash-vps），能通就用 tunnel，否则用 clash
.PARAMETER Check
  安装后立即跑一次 Start-ClaudeBrowser.ps1 -CheckOnly（需要代理已经可用）。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-browser.ps1                # 默认隧道模式，需先 setup-ssh-tunnel.ps1
  powershell -ExecutionPolicy Bypass -File .\install-browser.ps1 -Mode clash     # 没有 SSH 条件时回退
  powershell -ExecutionPolicy Bypass -File .\install-browser.ps1 -Mode tunnel -Check
#>
[CmdletBinding()]
param(
    [ValidateSet('auto', 'tunnel', 'clash')][string]$Mode = 'tunnel',
    [ValidateSet('auto', 'ego', 'chrome', 'edge', 'brave')][string]$Browser = 'auto',
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'ClashTools\DedicatedBrowser'),
    [string]$ConfigPath = '',
    [string]$SshAlias = 'clash-vps',
    [switch]$NoShortcut,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Source = Join-Path $Root 'browser'
if (-not (Test-Path -LiteralPath $Source)) { throw ('安装包不完整：缺少 browser 目录 ' + $Source) }

function Log([string]$m) { Write-Host ('[browser] ' + $m) }

# ---- 1) 选择模式 -----------------------------------------------------------
function Test-SshAlias([string]$Alias) {
    $ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $ssh) { $ssh = Get-Command ssh -ErrorAction SilentlyContinue }
    if (-not $ssh) { return $false }
    # ssh 认证失败会写 stderr，PS 5.1 在 Stop 模式下会把 stderr 当异常抛出，这里局部降级
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $ssh.Source -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new $Alias 'exit 0' 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    } finally { $ErrorActionPreference = $prev }
}

if ($Mode -eq 'auto') {
    if (Test-SshAlias $SshAlias) { $Mode = 'tunnel' } else { $Mode = 'clash' }
    Log ('auto 检测结果：' + $Mode + ' 模式')
}
if ($Mode -eq 'tunnel' -and -not (Test-SshAlias $SshAlias)) {
    throw ('tunnel 模式（默认）需要先运行 setup-ssh-tunnel.ps1 并把公钥加到 VPS；只想用 Clash 模式请加 -Mode clash。')
}

# ---- 2) 复制文件 -----------------------------------------------------------
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
foreach ($n in @('Start-ClaudeBrowser.ps1', 'Start-ClaudeBrowser.vbs', 'web-tz-agent.ps1')) {
    $p = Join-Path $Source $n
    if (-not (Test-Path -LiteralPath $p)) { throw ('缺少文件：' + $p) }
    Copy-Item -LiteralPath $p -Destination (Join-Path $InstallDir $n) -Force
}
foreach ($n in @('logs', 'runtime', 'profiles')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir $n) | Out-Null
}
if ($ConfigPath) {
    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw ('配置不存在：' + $ConfigPath) }
    Copy-Item -LiteralPath $ConfigPath -Destination (Join-Path $InstallDir 'launcher.config.json') -Force
} else {
    $template = Join-Path $Source ('launcher.config.' + $Mode + '.json')
    if (-not (Test-Path -LiteralPath $template)) { throw ('缺少配置：传 -ConfigPath，或把 launcher.config.' + $Mode + '.json 放进 browser/') }
    Copy-Item -LiteralPath $template -Destination (Join-Path $InstallDir 'launcher.config.json') -Force
}
Log ('已安装到 ' + $InstallDir)
Log ('代理模式：' + $Mode + '（launcher.config.json）')

# ---- 3) 快捷方式 -----------------------------------------------------------
if (-not $NoShortcut) {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'Start-ClaudeBrowser.ps1') -InstallShortcut -UseBrowser $Browser
    if ($LASTEXITCODE -ne 0) { throw '创建桌面快捷方式失败，见上面的错误。' }
}

# ---- 4) 可选体检 -----------------------------------------------------------
if ($Check) {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'Start-ClaudeBrowser.ps1') -CheckOnly
    exit $LASTEXITCODE
}

Log '完成。双击桌面「专用浏览器」启动；第一次会为该 profile 建立独立数据目录。'
Log '默认隧道模式；如模式选错，重新运行本脚本并指定 -Mode tunnel 或 -Mode clash 即可，profile 数据不会丢。'
