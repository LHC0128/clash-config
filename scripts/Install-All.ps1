#Requires -Version 5.1
<#
.SYNOPSIS
  一键：校验配置 → 生成 build/ → 安装 Clash Verge 客户端 → 可选安装专用浏览器 → 验收。
.DESCRIPTION
  前提：
  1. 已经按 docs/vps.md 把 build/vps/config.json 部署到自己的 VPS；
  2. 本机是 Windows，目标用户是管理员，已装 Clash Verge Rev 2.5.10+；
  3. 已填好 config.local.json。
  本脚本不修改 VPS，也不上传配置。
.EXAMPLE
  .\scripts\Install-All.ps1
  .\scripts\Install-All.ps1 -SkipBrowser
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config.local.json'),
    [switch]$SkipBrowser,
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$PS = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Log([string]$m) { Write-Host ('[install-all] ' + $m) }

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw '请用目标用户的管理员 PowerShell 运行，不要用 SYSTEM。'
}
if (-not (Test-Path -LiteralPath $ConfigPath)) { throw ('找不到配置：' + $ConfigPath + '。先复制 config.example.json 为 config.local.json。') }

Log '校验配置'
& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Test-Config.ps1') -ConfigPath $ConfigPath
if ($LASTEXITCODE -ne 0) { throw '配置校验失败，先修 config.local.json。' }

Log '生成 build/'
& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Render-All.ps1') -ConfigPath $ConfigPath
if ($LASTEXITCODE -ne 0) { throw '生成失败。' }

$cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$buildClient = Join-Path $Root 'build\client'
if (-not (Test-Path -LiteralPath (Join-Path $buildClient 'profiles.yaml'))) { throw 'build/client 不完整。' }

Log '安装 Clash Verge 配置（会覆盖现有 Verge 配置，先自动备份到桌面）'
& $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'windows\install-client.ps1') -SourceDir $buildClient
if ($LASTEXITCODE -ne 0) { throw 'install-client.ps1 失败。' }

if (-not $SkipBrowser -and $cfg.browser.enabled) {
    $mode = [string]$cfg.browser.mode
    Log ('安装专用浏览器，模式 ' + $mode)
    if ($mode -eq 'tunnel') {
        $sshCheck = Get-Command ssh.exe -ErrorAction SilentlyContinue
        if (-not $sshCheck) { throw '隧道模式需要 ssh.exe：先装 OpenSSH 客户端。' }
        # ssh 认证失败会写 stderr，PS 5.1 在 Stop 模式下会把 stderr 当异常抛出，这里局部降级
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $sshCheck.Source -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new $cfg.vps.sshAlias 'exit 0' 2>$null | Out-Null
            $sshRc = $LASTEXITCODE
        } finally { $ErrorActionPreference = $prevEap }
        if ($sshRc -ne 0) {
            throw ('ssh ' + $cfg.vps.sshAlias + ' 不通。先运行：windows\setup-ssh-tunnel.ps1 -HostAlias ' + $cfg.vps.sshAlias + ' -HostName ' + $cfg.vps.host + ' -User ' + $cfg.vps.sshUser + ' -ExpectExitIp ' + $cfg.residential.expectedExitIp + '，把公钥加到 VPS，再重跑。')
        }
    }
    & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'windows\install-browser.ps1') -Mode $mode -ConfigPath (Join-Path $buildClient 'launcher.config.json') -SshAlias $cfg.vps.sshAlias
    if ($LASTEXITCODE -ne 0) { throw 'install-browser.ps1 失败。' }
}

if (-not $SkipVerify) {
    Log '验收'
    & $PS -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'windows\verify-new-machine.ps1') -ConfigPath $ConfigPath
    if ($LASTEXITCODE -ne 0) { throw '验收有 FAIL，按上面的输出修。' }
}

Log '完成。'
