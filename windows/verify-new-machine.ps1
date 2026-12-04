#Requires -Version 5.1
<#
.SYNOPSIS
  新电脑安装后的一键验收：TUN、代理端口、Claude 出口、非 Claude 出口、DNS、kill-switch、专用浏览器。
.DESCRIPTION
  只读检查，不改配置。需要 Clash Verge 正在运行、TUN 已开。
  退出码：0 = 无 FAIL（允许 WARN）；1 = 有 FAIL。
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\verify-new-machine.ps1
  powershell -ExecutionPolicy Bypass -File .\verify-new-machine.ps1 -SkipBrowser
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [string]$ProxyUrl = 'http://127.0.0.1:7897',
    [int]$ClashApiPort = 9097,
    [string]$ExpectClaudeIp = '',
    [string]$ExpectVpsIp = '',
    [int]$TimeoutSec = 25,
    [switch]$SkipBrowser,
    [switch]$SkipKillSwitch
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$script:Pass = 0
$script:Warn = 0
$script:Fail = 0

# 路由模式：split（默认，分流：普通流量走 VPS IP）/ full（可选，服务器端全量住宅：普通流量也走住宅 IP）
$routingMode = 'split'
$ExpectOtherIp = $ExpectVpsIp
$OtherLabel = 'VPS'

if ($ConfigPath) {
    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw ('配置不存在：' + $ConfigPath) }
    $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $ExpectClaudeIp = [string]$cfg.residential.expectedExitIp
    $ExpectVpsIp = [string]$cfg.vps.publicIp
    $ProxyUrl = 'http://127.0.0.1:' + [string]$cfg.client.mixedPort
    $ClashApiPort = [int]$cfg.client.controllerPort
    if ($cfg.PSObject.Properties['routing'] -and $cfg.routing -and $cfg.routing.mode) {
        $routingMode = ([string]$cfg.routing.mode).Trim().ToLowerInvariant()
    }
    if ($routingMode -notin @('split', 'full')) { $routingMode = 'split' }
    if ($routingMode -eq 'full') { $ExpectOtherIp = $ExpectClaudeIp; $OtherLabel = '住宅' }
    else { $ExpectOtherIp = $ExpectVpsIp; $OtherLabel = 'VPS' }
}

function Add-Result([string]$Status, [string]$Item, [string]$Detail) {
    switch ($Status) {
        'PASS' { $script:Pass++; $c = 'Green' }
        'WARN' { $script:Warn++; $c = 'Yellow' }
        'FAIL' { $script:Fail++; $c = 'Red' }
        default { $c = 'Gray' }
    }
    Write-Host ('[' + $Status + '] ' + $Item) -ForegroundColor $c -NoNewline
    Write-Host ('  ' + $Detail) -ForegroundColor $c
}
function Test-Tcp([int]$Port, [int]$TimeoutMs = 1500) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch { return $false } finally { $client.Dispose() }
}
function Invoke-Curl([string]$Url, [string]$Proxy = '', [switch]$NoProxy) {
    $a = @('-sS', '--max-time', [string]$TimeoutSec, '--connect-timeout', '10')
    if ($NoProxy) { $a += @('--noproxy', '*') }
    elseif ($Proxy) { $a += @('--proxy', $Proxy) }
    $a += @('--', $Url)
    $out = & $script:Curl @a 2>&1
    return [pscustomobject]@{ Code = $LASTEXITCODE; Text = (($out | Out-String).Trim()) }
}
function Get-Ip([string]$Text) {
    $m = [regex]::Match($Text, '(?m)^\s*ip=([0-9a-fA-F:.]+)\s*$')
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    if ($Text -match '^\d{1,3}(\.\d{1,3}){3}$') { return $Text.Trim() }
    return ''
}

$script:Curl = Join-Path $env:SystemRoot 'System32\curl.exe'
Write-Host ''
Write-Host '=== 新电脑验收 ===' -ForegroundColor Cyan
Write-Host ('路由模式：' + $(if ($routingMode -eq 'full') { 'full（可选全量住宅：Claude 与普通流量都应从住宅 IP 出去）' } else { 'split（默认分流：Claude/AI → 住宅，普通流量 → VPS）' }))

if (-not (Test-Path -LiteralPath $script:Curl)) {
    Add-Result 'FAIL' 'curl.exe' '找不到，无法做出口检查（Windows 10 1803+ 应自带）'
    exit 1
}

# 1) 进程 / TUN / 端口
$verge = @(Get-Process clash-verge -ErrorAction SilentlyContinue)
if ($verge.Count -gt 0) { Add-Result 'PASS' 'Clash Verge 进程' ('PID ' + (($verge | ForEach-Object Id) -join ',')) }
else { Add-Result 'FAIL' 'Clash Verge 进程' '没有运行' }

$core = @(Get-Process verge-mihomo -ErrorAction SilentlyContinue)
if ($core.Count -gt 0) { Add-Result 'PASS' 'mihomo 核心' ('PID ' + (($core | ForEach-Object Id) -join ',')) }
else { Add-Result 'FAIL' 'mihomo 核心' '没有运行（Verge 里点「重启内核」）' }

$tun = Get-NetAdapter -Name 'Meta' -ErrorAction SilentlyContinue
if ($tun -and $tun.Status -eq 'Up') { Add-Result 'PASS' 'TUN 网卡' ('Meta / ' + $tun.InterfaceDescription) }
else { Add-Result 'FAIL' 'TUN 网卡' 'Meta 不存在或未 Up：Verge 设置里打开 TUN，并安装服务模式' }

$sysProxy = (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -Name ProxyEnable -ErrorAction SilentlyContinue).ProxyEnable
if ($sysProxy -eq 1) { Add-Result 'WARN' '系统代理' 'ProxyEnable=1；本方案用 TUN，建议关闭系统代理' }
else { Add-Result 'PASS' '系统代理' '已关闭（TUN 接管）' }

if (Test-Tcp 7897) { Add-Result 'PASS' '混合代理端口' '127.0.0.1:7897 可连' }
else { Add-Result 'FAIL' '混合代理端口' '127.0.0.1:7897 不通' }

if (Test-Tcp $ClashApiPort) { Add-Result 'PASS' '外部控制器' ('127.0.0.1:' + $ClashApiPort + ' 可连') }
else { Add-Result 'WARN' '外部控制器' ('127.0.0.1:' + $ClashApiPort + ' 不通：Verge 设置 → Clash 设置 → 外部控制器') }

# 2) 出口
$direct = Invoke-Curl 'https://api.ipify.org' -NoProxy
$directIp = $direct.Text.Trim()
if ($directIp -match '^\d{1,3}(\.\d{1,3}){3}$') { Add-Result 'PASS' '非 Claude 出口（--noproxy）' ($directIp + '；TUN 下仍走链路，仅作对照') }
else { Add-Result 'WARN' '非 Claude 出口（--noproxy）' ('探测失败：' + $direct.Text) }

$claude = Invoke-Curl 'https://claude.ai/cdn-cgi/trace' -Proxy $ProxyUrl
$claudeIp = Get-Ip $claude.Text
if (-not $ExpectClaudeIp) { Add-Result 'WARN' 'Claude 出口' ($(if ($claudeIp) { $claudeIp } else { '无/失败' }) + '（未配置期望值）') }
elseif ($claudeIp -eq $ExpectClaudeIp) { Add-Result 'PASS' 'Claude 出口' ($claudeIp + '（住宅）') }
else { Add-Result 'FAIL' 'Claude 出口' ('实测 ' + $(if ($claudeIp) { $claudeIp } else { '无/失败' }) + '，期望 ' + $ExpectClaudeIp) }

$other = Invoke-Curl 'https://api.ipify.org' -Proxy $ProxyUrl
$otherIp = $other.Text.Trim()
if (-not $ExpectOtherIp) { Add-Result 'WARN' ('普通流量出口（' + $OtherLabel + '）') ($otherIp + '（未配置期望值）') }
elseif ($otherIp -eq $ExpectOtherIp) { Add-Result 'PASS' ('普通流量出口（' + $OtherLabel + '）') ($otherIp + '（' + $OtherLabel + '）') }
elseif ($otherIp -match '^\d{1,3}(\.\d{1,3}){3}$') { Add-Result 'WARN' ('普通流量出口（' + $OtherLabel + '）') ('实测 ' + $otherIp + '，期望 ' + $ExpectOtherIp) }
else { Add-Result 'FAIL' ('普通流量出口（' + $OtherLabel + '）') ('探测失败：' + $other.Text) }

if ($routingMode -eq 'full') {
    # 全量住宅：Claude 与普通流量必须是同一个出口（住宅 IP），而且不能是 VPS 机房 IP
    if ($claudeIp -and $otherIp -and $claudeIp -eq $otherIp) {
        if ($ExpectVpsIp -and $claudeIp -eq $ExpectVpsIp) { Add-Result 'FAIL' '全量住宅出口' ('出口是 VPS IP ' + $claudeIp + '：服务端没有走住宅') }
        else { Add-Result 'PASS' '全量住宅出口' ('Claude 与普通流量同为 ' + $claudeIp + '（住宅）') }
    }
    elseif ($claudeIp -and $otherIp) { Add-Result 'FAIL' '全量住宅出口' ('出口不一致：Claude ' + $claudeIp + ' / 普通 ' + $otherIp + '（全量模式应该都是住宅）') }
}
elseif ($claudeIp -and $directIp -and $claudeIp -ne $directIp) { Add-Result 'PASS' '出口分流' 'Claude 出口 != 其它出口（住宅 vs VPS）' }
elseif ($claudeIp -and $directIp) { Add-Result 'FAIL' '出口分流' '两者相同：Claude 没有走住宅' }

# 3) DNS / 计划任务
$shield = Join-Path $PSScriptRoot 'scripts\tun-dns-shield.ps1'
if (Test-Path -LiteralPath $shield) {
    $status = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $shield -Action Status 2>&1 | Out-String)
    if ($tun -and $tun.Status -eq 'Up' -and $status -match '198\.18\.0\.2') { Add-Result 'PASS' 'DNS Shield' '物理网卡 DNS 已指向 TUN' }
    elseif ($tun -and $tun.Status -eq 'Up') { Add-Result 'WARN' 'DNS Shield' ('任务尚未生效，等 1 分钟或手动运行：' + $status.Trim()) }
    else { Add-Result 'WARN' 'DNS Shield' 'TUN 未开，shield 处于恢复状态' }
} else { Add-Result 'WARN' 'DNS Shield' '包内缺少 scripts\tun-dns-shield.ps1' }

foreach ($tn in @('Clash-TunDnsShield', 'Claude-KillSwitch-Repair')) {
    $t = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
    if ($t) { Add-Result 'PASS' ('计划任务 ' + $tn) ([string]$t.State) }
    else { Add-Result 'FAIL' ('计划任务 ' + $tn) '未注册：重新运行 install-client.ps1' }
}

# 4) kill-switch
if (-not $SkipKillSwitch) {
    $ks = Join-Path $PSScriptRoot 'scripts\claude-killswitch.ps1'
    if (Test-Path -LiteralPath $ks) {
        $out = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ks -Action Verify 2>&1 | Out-String)
        if ($LASTEXITCODE -eq 0 -and $out -match 'RESULT\s*:\s*SKIP') { Add-Result 'WARN' 'Claude kill-switch' '未安装 Claude 桌面版/原生 Claude Code，暂无需保护' }
        elseif ($LASTEXITCODE -eq 0) { Add-Result 'PASS' 'Claude kill-switch' '规则与环境一致' }
        else { Add-Result 'WARN' 'Claude kill-switch' ('有漂移或未安装 Claude；手动跑 -Action Apply。' + (($out.Trim() -split ([string][char]10)) | Select-Object -Last 1)) }
    } else { Add-Result 'WARN' 'Claude kill-switch' '包内缺少 scripts\claude-killswitch.ps1' }
}

# 5) 专用浏览器
if (-not $SkipBrowser) {
    $bd = Join-Path $env:LOCALAPPDATA 'ClashTools\DedicatedBrowser'
    $cfg = Join-Path $bd 'launcher.config.json'
    if ((Test-Path -LiteralPath $cfg) -and (Test-Path -LiteralPath (Join-Path $bd 'Start-ClaudeBrowser.ps1'))) {
        $mode = '未知'
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json; $mode = if ($j.Tunnel -and $j.Tunnel.Enabled) { 'tunnel' } else { 'clash' } } catch { }
        Add-Result 'PASS' '专用浏览器' ('已安装，模式 ' + $mode + '；运行 -CheckOnly 做启动前体检')
    } else { Add-Result 'WARN' '专用浏览器' '未安装：运行 install-browser.ps1' }
}

Write-Host ''
$total = $script:Pass + $script:Warn + $script:Fail
Write-Host ('结果：' + $script:Pass + ' PASS / ' + $script:Warn + ' WARN / ' + $script:Fail + ' FAIL（共 ' + $total + ' 项）') -ForegroundColor $(if ($script:Fail -gt 0) { 'Red' } elseif ($script:Warn -gt 0) { 'Yellow' } else { 'Green' })
if ($script:Fail -gt 0) { exit 1 }
exit 0
