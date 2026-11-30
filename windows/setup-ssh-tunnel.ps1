#Requires -Version 5.1
<#
.SYNOPSIS
  为新电脑准备「专用浏览器」的 SSH 隧道：生成密钥、写 ~/.ssh/config 别名、验证 1081->VPS:1080。
.DESCRIPTION
  只在本机生成密钥，私钥不写进安装包。公钥需要追加到 VPS 的 /root/.ssh/authorized_keys。
  脚本会打印一条"在已能登录的机器上执行"的命令，复制执行即可。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup-ssh-tunnel.ps1
  powershell -ExecutionPolicy Bypass -File .\setup-ssh-tunnel.ps1 -TestOnly
#>
[CmdletBinding()]
param(
    [string]$HostAlias = 'clash-vps',
    [string]$HostName = '',
    [string]$User = 'root',
    [string]$KeyPath = (Join-Path $env:USERPROFILE '.ssh\clash_vps_ed25519'),
    [int]$LocalPort = 1081,
    [int]$RemotePort = 1080,
    [string]$ExpectExitIp = '',
    [switch]$NoConfig,
    [switch]$TestOnly
)

$ErrorActionPreference = 'Stop'
if (-not $HostName) { throw '缺少 -HostName：传你的 VPS IP/域名（从 config.local.json 的 vps.host 取）。' }
$SshConfig = Join-Path $env:USERPROFILE '.ssh\config'
$StartMarker = '# >>> Clash new-machine: ' + $HostAlias + ' >>>'
$EndMarker = '# <<< Clash new-machine: ' + $HostAlias + ' <<<'
$CRLF = [string][char]13 + [string][char]10

function Log([string]$m) { Write-Host ('[ssh] ' + $m) }
function Get-SshExe {
    $c = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $c) { $c = Get-Command ssh -ErrorAction SilentlyContinue }
    if (-not $c) { throw '找不到 ssh.exe：设置 → 应用 → 可选功能 → 添加「OpenSSH 客户端」。' }
    return $c.Source
}
function Test-Port([int]$Port, [int]$TimeoutMs = 800) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch { return $false } finally { $client.Dispose() }
}
function Test-Alias([string]$ssh, [string]$Alias) {
    # ssh 把 known_hosts 警告 / 认证失败写到 stderr，PS 5.1 在 Stop 模式下会把 stderr 当异常抛出
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new $Alias 'echo SSH_OK' 2>&1
        return ($LASTEXITCODE -eq 0 -and (($out | Out-String) -match 'SSH_OK'))
    } finally { $ErrorActionPreference = $prev }
}
function Show-PubkeyHelp([string]$KeyPath) {
    $pubPath = $KeyPath + '.pub'
    $pub = (Get-Content -LiteralPath $pubPath -Raw).Trim()
    Write-Host ''
    Write-Host '公钥还没有被 VPS 接受。二选一：' -ForegroundColor Yellow
    Write-Host ''
    Write-Host ('A) 在另一台已经能 ssh ' + $HostAlias + ' 的电脑上执行（推荐）：') -ForegroundColor Cyan
    Write-Host ('ssh ' + $HostAlias + ' "grep -qxF ''' + $pub + ''' /root/.ssh/authorized_keys || echo ''' + $pub + ''' >> /root/.ssh/authorized_keys"')
    Write-Host ''
    Write-Host 'B) 如果 VPS 还允许 root 密码登录，在本机执行：' -ForegroundColor Cyan
    Write-Host ('type "' + $pubPath + '" | ssh ' + $User + '@' + $HostName + ' "mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"')
    Write-Host ''
    Write-Host '加好后重新运行本脚本（不要加 -TestOnly）。' -ForegroundColor Yellow
}

$ssh = Get-SshExe
$sshKeygen = Get-Command ssh-keygen.exe -ErrorAction SilentlyContinue
if (-not $sshKeygen) { $sshKeygen = Get-Command ssh-keygen -ErrorAction SilentlyContinue }

if (-not $TestOnly) {
    # ---- 1) 密钥 ------------------------------------------------------------
    if (-not (Test-Path -LiteralPath $KeyPath)) {
        if (-not $sshKeygen) { throw '找不到 ssh-keygen，无法生成密钥。' }
        $keyDir = Split-Path -Parent $KeyPath
        if (-not (Test-Path -LiteralPath $keyDir)) { New-Item -ItemType Directory -Force -Path $keyDir | Out-Null }
        Log ('生成新密钥：' + $KeyPath)
        & $sshKeygen.Source -t ed25519 -f $KeyPath -N '""' -C ('clash-' + $env:COMPUTERNAME) | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen 失败。' }
    } else {
        Log ('复用已有密钥：' + $KeyPath)
    }

    # ---- 2) ~/.ssh/config ---------------------------------------------------
    if (-not $NoConfig) {
        $dir = Split-Path -Parent $SshConfig
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $text = ''
        if (Test-Path -LiteralPath $SshConfig) { $text = [IO.File]::ReadAllText($SshConfig) }

        # 去掉本脚本写过的块
        $marked = '(?ms)^' + [regex]::Escape($StartMarker) + '\s*.*?^' + [regex]::Escape($EndMarker) + '\s*\r?\n?'
        $text = [regex]::Replace($text, $marked, '')
        # 去掉没有标记的同名 Host 块（从 Host 行到下一个 Host 或文件末尾）
        $bare = '(?ms)^Host\s+' + [regex]::Escape($HostAlias) + '\s*\r?\n(?:[ \t]+.*(?:\r?\n|$))*'
        $text = [regex]::Replace($text, $bare, '')
        $text = $text.TrimEnd()

        $keyForConfig = $KeyPath.Replace('\', '/')
        $block = @(
            $StartMarker,
            ('Host ' + $HostAlias),
            ('    HostName ' + $HostName),
            ('    User ' + $User),
            ('    IdentityFile ' + $keyForConfig),
            '    IdentitiesOnly yes',
            '    PreferredAuthentications publickey',
            '    ConnectTimeout 15',
            '    ServerAliveInterval 30',
            '    ServerAliveCountMax 3',
            $EndMarker
        ) -join $CRLF

        if ($text) { $newText = $text + $CRLF + $CRLF + $block + $CRLF }
        else { $newText = $block + $CRLF }
        [IO.File]::WriteAllText($SshConfig, $newText, (New-Object Text.UTF8Encoding($false)))
        Log ('已写入 ' + $SshConfig + ' 的 Host ' + $HostAlias + ' 段')
    }
}

# ---- 3) 验证登录 -----------------------------------------------------------
if (-not (Test-Alias $ssh $HostAlias)) {
    Show-PubkeyHelp $KeyPath
    exit 2
}
Log ('ssh ' + $HostAlias + ' 登录成功')

# ---- 4) 验证隧道 + 出口 ----------------------------------------------------
$forward = '{0}:127.0.0.1:{1}' -f $LocalPort, $RemotePort
$targs = @('-N', '-o', 'ExitOnForwardFailure=yes', '-o', 'BatchMode=yes', '-o', 'ServerAliveInterval=30', '-o', 'ServerAliveCountMax=3', '-L', $forward, $HostAlias)
$proc = Start-Process -FilePath $ssh -ArgumentList $targs -WindowStyle Hidden -PassThru
try {
    $ok = $false
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 250
        if ($proc.HasExited) { break }
        if (Test-Port $LocalPort) { $ok = $true; break }
    }
    if (-not $ok) { throw ('隧道没有在 15 秒内监听 127.0.0.1:' + $LocalPort) }

    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if (-not (Test-Path -LiteralPath $curl)) { throw '找不到 curl.exe（Windows 10 1803+ 自带）。' }
    $socks = 'socks5h://127.0.0.1:' + $LocalPort
    $trace = (& $curl -sS --max-time 25 --proxy $socks 'https://claude.ai/cdn-cgi/trace' 2>&1 | Out-String)
    $ip = ''
    $m = [regex]::Match($trace, '(?m)^\s*ip=([0-9a-fA-F:.]+)\s*$')
    if ($m.Success) { $ip = $m.Groups[1].Value.Trim() }
    $nonClaude = (& $curl -sS --max-time 20 --proxy $socks 'https://api.ipify.org' 2>&1 | Out-String).Trim()

    Log ('Claude 探针出口：' + $(if ($ip) { $ip } else { '未识别' }))
    Log ('普通流量出口：' + $nonClaude)
    if ($ExpectExitIp -and $ip -ne $ExpectExitIp) {
        Write-Host ('[ssh] 出口与期望不符（期望 ' + $ExpectExitIp + '）：检查 VPS 的 Xray 分流是否仍把 Claude 指向住宅。') -ForegroundColor Yellow
        exit 1
    }
    if (-not $ExpectExitIp) { Log '未提供 -ExpectExitIp，跳过出口比对' }
    Log '隧道验证通过。接下来运行 install-browser.ps1 -Mode tunnel -ConfigPath <生成的 launcher.config.json>'
    exit 0
} finally {
    try { if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } } catch { }
}
