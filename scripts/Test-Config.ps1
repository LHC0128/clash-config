#Requires -Version 5.1
<#
.SYNOPSIS
  校验 config.local.json，不连接 VPS、不改系统。
.DESCRIPTION
  在 Render-All.ps1 / Install-All.ps1 之前运行。只打印脱敏摘要，不打印密码。
  退出码：0 = 通过；1 = 有错误。
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config.local.json')
)

$ErrorActionPreference = 'Stop'
$errors = New-Object System.Collections.ArrayList
function Err([string]$m) { [void]$errors.Add($m) }
function IsIp([string]$s) { $null -ne ($s -as [Net.IPAddress]) }
function IsPort($v) { return ($v -is [int] -or $v -match '^\d+$') -and [int]$v -ge 1 -and [int]$v -le 65535 }

if (-not (Test-Path -LiteralPath $ConfigPath)) { throw ('找不到配置：' + $ConfigPath) }
try { $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { throw ('不是合法 JSON：' + $_.Exception.Message) }

foreach ($pair in @(
    @('vps.host', $cfg.vps.host), @('vps.port', $cfg.vps.port), @('vps.uuid', $cfg.vps.uuid),
    @('vps.sni', $cfg.vps.sni), @('vps.sshAlias', $cfg.vps.sshAlias),
    @('vps.realityPublicKey', $cfg.vps.realityPublicKey), @('vps.realityPrivateKey', $cfg.vps.realityPrivateKey),
    @('vps.realityShortId', $cfg.vps.realityShortId),
    @('residential.host', $cfg.residential.host), @('residential.port', $cfg.residential.port),
    @('residential.expectedExitIp', $cfg.residential.expectedExitIp),
    @('client.nodeName', $cfg.client.nodeName), @('client.profileUid', $cfg.client.profileUid)
)) {
    if ($null -eq $pair[1] -or [string]::IsNullOrWhiteSpace([string]$pair[1])) { Err ('缺少 ' + $pair[0]) }
}

if ($cfg.vps.uuid -and $cfg.vps.uuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { Err 'vps.uuid 不是合法 UUID' }
if ($cfg.vps.guest -and $cfg.vps.guest.enabled -and $cfg.vps.guest.uuid -and $cfg.vps.guest.uuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { Err 'vps.guest.uuid 不是合法 UUID' }

# iPad / OneXray（默认开，独立 UUID）
$ipadOn = $false
if ($cfg.PSObject.Properties['ipad'] -and $cfg.ipad -and $cfg.ipad.enabled) {
    $ipadOn = $true
    if ([string]::IsNullOrWhiteSpace([string]$cfg.ipad.uuid)) {
        Err 'ipad.enabled=true 但 ipad.uuid 为空：在 VPS 上执行 xray uuid，填进 config.local.json'
    } elseif ($cfg.ipad.uuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        Err 'ipad.uuid 不是合法 UUID'
    } elseif ($cfg.vps.uuid -and $cfg.ipad.uuid -eq $cfg.vps.uuid) {
        Err 'ipad.uuid 和 vps.uuid 相同：iPad 要用独立 UUID，才能单独吊销'
    }
    if ($cfg.ipad.email -eq 'guest1') { Err 'ipad.email 不能和访客的 guest1 相同' }
}
# Hysteria2（QUIC/UDP）：默认开；证书域名默认由 VPS IP 推出
$hy2On = $false
if ($cfg.PSObject.Properties['hy2'] -and $cfg.hy2 -and $cfg.hy2.enabled) {
    $hy2On = $true
    if ([string]::IsNullOrWhiteSpace([string]$cfg.hy2.password) -or [string]$cfg.hy2.password -like 'REPLACE*') {
        Err 'hy2.enabled=true 但 hy2.password 为空/占位符：运行 Init-Config.ps1 重新生成，或手工填一个至少 16 位的密码'
    } elseif (([string]$cfg.hy2.password).Length -lt 12) {
        Err 'hy2.password 至少 12 位'
    }
    foreach ($p in @(@('hy2.port', $cfg.hy2.port), @('hy2.altPort', $cfg.hy2.altPort))) {
        if (-not (IsPort $p[1])) { Err ($p[0] + ' 不是 1-65535 的端口') }
    }
    if ($cfg.hy2.port -and $cfg.hy2.altPort -and [int]$cfg.hy2.port -eq [int]$cfg.hy2.altPort) { Err 'hy2.altPort 不能和 hy2.port 相同' }
    $hy2Domain = [string]$cfg.hy2.certDomain
    if (-not $hy2Domain) {
        if ([string]$cfg.vps.host -match '^\d{1,3}(\.\d{1,3}){3}$') {
            $hy2Domain = ([string]$cfg.vps.host).Replace('.', '-') + '.sslip.io'
        } else {
            Err 'hy2.certDomain 为空且 vps.host 不是 IP：请填一个解析到 VPS 的域名（Let''s Encrypt 证书用）'
        }
    }
    if ($hy2Domain -and $hy2Domain -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { Err ('hy2.certDomain 不合法：' + $hy2Domain) }
}
if ($cfg.vps.realityShortId -and $cfg.vps.realityShortId -notmatch '^[0-9a-fA-F]{0,16}$') { Err 'vps.realityShortId 必须是 0-16 位十六进制' }
if ($cfg.vps.realityPublicKey -and $cfg.vps.realityPublicKey -notmatch '^[A-Za-z0-9_-]{40,64}$') { Err 'vps.realityPublicKey 看起来不是 base64url 公钥' }

foreach ($p in @(@('vps.port', $cfg.vps.port), @('vps.sshPort', $cfg.vps.sshPort), @('residential.port', $cfg.residential.port), @('client.mixedPort', $cfg.client.mixedPort), @('client.controllerPort', $cfg.client.controllerPort))) {
    if (-not (IsPort $p[1])) { Err ($p[0] + ' 不是 1-65535 的端口') }
}
if ($cfg.vps.host -and -not (IsIp $cfg.vps.host) -and $cfg.vps.host -notmatch '^[A-Za-z0-9.-]+$') { Err 'vps.host 既不是 IP 也不是合法域名' }
if ($cfg.residential.host -and -not (IsIp $cfg.residential.host) -and $cfg.residential.host -notmatch '^[A-Za-z0-9.-]+$') { Err 'residential.host 既不是 IP 也不是合法域名' }
if ($cfg.residential.expectedExitIp -and -not (IsIp $cfg.residential.expectedExitIp)) { Err 'residential.expectedExitIp 不是合法 IP' }
if ($cfg.residential.protocol -and $cfg.residential.protocol -notin @('socks5', 'http')) { Err 'residential.protocol 只支持 socks5 或 http' }

# 路由模式：split（默认，分流）/ full（可选，服务器端全量住宅）
$routingMode = 'split'
if ($cfg.PSObject.Properties['routing'] -and $cfg.routing -and $cfg.routing.mode) {
    $routingMode = ([string]$cfg.routing.mode).Trim().ToLowerInvariant()
}
if ($routingMode -notin @('split', 'full')) { Err ('routing.mode 只支持 split（默认分流）或 full（可选服务器端全量住宅），当前：' + $routingMode) }
if ($cfg.client.profileUid -and $cfg.client.profileUid -notmatch '^[A-Za-z0-9_-]+$') { Err 'client.profileUid 只能包含字母、数字、下划线、短横线' }

if ($cfg.vps.host -eq '203.0.113.10') { Err 'vps.host 还是文档示例 203.0.113.10' }
if ($cfg.residential.host -eq '198.51.100.20' -or $cfg.residential.expectedExitIp -eq '198.51.100.20') { Err '住宅代理还是文档示例 198.51.100.20' }
if ($cfg.vps.realityPublicKey -like 'REPLACE*' -or $cfg.vps.realityPrivateKey -like 'REPLACE*') { Err 'REALITY 密钥还是 REPLACE 占位符' }
if ($cfg.residential.username -like 'REPLACE*' -or $cfg.residential.password -like 'REPLACE*') { Err '住宅账密还是 REPLACE 占位符' }
if ($cfg.vps.publicIp -and $cfg.residential.expectedExitIp -and $cfg.vps.publicIp -eq $cfg.residential.expectedExitIp) { Err 'vps.publicIp 和 residential.expectedExitIp 相同：Claude 会从 VPS 出口出去' }

Write-Host ''
Write-Host '=== 配置摘要（已脱敏） ===' -ForegroundColor Cyan
Write-Host ('VPS        : ' + $cfg.vps.host + ':' + $cfg.vps.port + '  SSH ' + $cfg.vps.sshUser + '@' + $cfg.vps.host + ':' + $cfg.vps.sshPort)
Write-Host ('Reality    : SNI=' + $cfg.vps.sni + '  shortId=' + $cfg.vps.realityShortId)
Write-Host ('Residential: ' + $cfg.residential.protocol + '://' + $cfg.residential.host + ':' + $cfg.residential.port + '  expected=' + $cfg.residential.expectedExitIp + '  ' + $cfg.residential.city + '/' + $cfg.residential.country)
Write-Host ('Client     : ' + $cfg.client.nodeName + '  mixed=' + $cfg.client.mixedPort + '  controller=' + $cfg.client.controllerPort)
$routingLabel = if ($routingMode -eq 'full') { 'full（可选全量住宅：所有出站 → 住宅 IP）' }
    elseif ($routingMode -eq 'split') { 'split（默认分流：Claude/AI/Google 及专用浏览器 → 住宅，其余 VPS 直出）' }
    else { '非法值：' + $routingMode + '（只支持 split / full）' }
Write-Host ('Routing    : ' + $routingLabel)
Write-Host ('Browser    : ' + $cfg.browser.mode + '  ' + $cfg.browser.preferred)
if ($ipadOn) { Write-Host ('iPad       : 开（独立 UUID；Render 后生成 ipad-link.txt + ipad-qr.png）') }
else { Write-Host 'iPad       : 关' }
if ($hy2On) { Write-Host ('Hysteria2  : 开（UDP ' + $cfg.hy2.port + ' + ' + $cfg.hy2.altPort + '；Render 后生成 hy2-link.txt + sing-box.json）') }
else { Write-Host 'Hysteria2  : 关' }
Write-Host ''

if ($errors.Count -gt 0) {
    Write-Host ('FAIL: ' + $errors.Count + ' 个问题') -ForegroundColor Red
    foreach ($e in $errors) { Write-Host ('  - ' + $e) -ForegroundColor Red }
    exit 1
}
Write-Host 'OK: 配置通过校验' -ForegroundColor Green
exit 0
