#Requires -Version 5.1
<#
.SYNOPSIS
  读取 config.local.json，生成 Clash Verge profile、Script.js、launcher.config.json 和 Xray 服务端配置。
.DESCRIPTION
  只生成 build/ 下的文件，不改系统、不连 VPS。
  默认还会生成 build/client/xray-link.txt 和 xray-qr.png（主节点的 vless 链接与二维码，手机 / iPad 的 OneXray 扫码用）。
  生成后由 Install-All.ps1 安装客户端，或按 docs/vps.md 部署服务端。
.EXAMPLE
  .\scripts\Render-All.ps1
  .\scripts\Render-All.ps1 -ConfigPath .\config.local.json -OutDir .\build
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path (Split-Path $PSScriptRoot -Parent) 'config.local.json'),
    [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'build')
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Templates = Join-Path $Root 'templates'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Log([string]$m) { Write-Host ('[render] ' + $m) }
function Req($Value, [string]$Name) {
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
        throw ('config.local.json 缺少必填项：' + $Name)
    }
}
function Q([string]$s) {
    if ($null -eq $s) { return '""' }
    return '"' + $s.Replace('\', '\\').Replace('"', '\"') + '"'
}
function Render([string]$TemplatePath, [hashtable]$Map) {
    $text = Get-Content -LiteralPath $TemplatePath -Raw -Encoding UTF8
    foreach ($k in $Map.Keys) {
        $text = $text.Replace('{{' + $k + '}}', [string]$Map[$k])
    }
    $left = [regex]::Matches($text, '\{\{[A-Z0-9_]+\}\}')
    if ($left.Count -gt 0) {
        $names = ($left | ForEach-Object { $_.Value } | Sort-Object -Unique) -join ', '
        throw ('模板还有未替换的占位符（' + (Split-Path $TemplatePath -Leaf) + '）：' + $names)
    }
    return $text
}
function Write-Text([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw ('找不到配置：' + $ConfigPath + '。先复制 config.example.json 为 config.local.json 并填写。')
}
try { $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json }
catch { throw ('config.local.json 不是合法 JSON：' + $_.Exception.Message) }

# ---- 必填校验 --------------------------------------------------------------
Req $cfg.vps.host 'vps.host'
Req $cfg.vps.port 'vps.port'
Req $cfg.vps.uuid 'vps.uuid'
Req $cfg.vps.sni 'vps.sni'
Req $cfg.vps.realityPublicKey 'vps.realityPublicKey'
Req $cfg.vps.realityPrivateKey 'vps.realityPrivateKey'
Req $cfg.vps.realityShortId 'vps.realityShortId'
Req $cfg.vps.sshAlias 'vps.sshAlias'
Req $cfg.residential.host 'residential.host'
Req $cfg.residential.port 'residential.port'
Req $cfg.residential.expectedExitIp 'residential.expectedExitIp'
Req $cfg.client.nodeName 'client.nodeName'
Req $cfg.client.profileUid 'client.profileUid'
if ($cfg.client.profileUid -notmatch '^[A-Za-z0-9_-]+$') { throw 'client.profileUid 只能包含字母、数字、下划线、短横线。' }

$protocol = [string]$cfg.residential.protocol
if ($protocol -notin @('socks5', 'http')) { throw 'residential.protocol 只支持 socks5 或 http。' }
if ($cfg.vps.guest -and $cfg.vps.guest.enabled) {
    Req $cfg.vps.guest.port 'vps.guest.port'
    Req $cfg.vps.guest.uuid 'vps.guest.uuid'
}
if ($cfg.vps.realityPublicKey -like 'REPLACE*' -or $cfg.vps.realityPrivateKey -like 'REPLACE*' -or $cfg.vps.realityShortId -like 'REPLACE*') {
    throw 'REALITY 密钥还是占位符：先在自己的 VPS 上生成（xray x25519 / xray uuid）。'
}
if ($cfg.vps.host -eq '203.0.113.10' -or $cfg.residential.host -eq '198.51.100.20' -or $cfg.residential.expectedExitIp -eq '198.51.100.20') {
    throw '配置还是文档示例值（203.0.113.x / 198.51.100.x）：换成你自己的 VPS 和住宅代理。'
}

# ---- 生成客户端 ------------------------------------------------------------
$clientOut = Join-Path $OutDir 'client'
$profilesOut = Join-Path $clientOut 'profiles'
$vpsOut = Join-Path $OutDir 'vps'
New-Item -ItemType Directory -Force -Path $profilesOut | Out-Null
New-Item -ItemType Directory -Force -Path $vpsOut | Out-Null

$node = [string]$cfg.client.nodeName
$uid = [string]$cfg.client.profileUid
$epoch = [string][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

$mihomoMap = @{
    'MIXED_PORT'      = [string]$cfg.client.mixedPort
    'NODE_NAME'       = $node
    'VPS_HOST'        = (Q ([string]$cfg.vps.host))
    'VPS_PORT'        = [string]$cfg.vps.port
    'VPS_UUID'        = (Q ([string]$cfg.vps.uuid))
    'VPS_SNI'         = (Q ([string]$cfg.vps.sni))
    'REALITY_PUBKEY'  = [string]$cfg.vps.realityPublicKey
    'REALITY_SHORTID' = [string]$cfg.vps.realityShortId
    'PROXY_GROUP'     = [string]$cfg.client.proxyGroup
}
$mihomo = Render (Join-Path $Templates 'mihomo.yaml.tpl') $mihomoMap
Write-Text (Join-Path $profilesOut ($uid + '.yaml')) $mihomo

$script = Render (Join-Path $Templates 'Script.js') @{
    'NODE_NAME'    = $node
    'CLAUDE_GROUP' = [string]$cfg.client.claudeGroup
    'AI_GROUP'     = [string]$cfg.client.aiGroup
}
$script = $script.Replace('MATCH,PROXY', ('MATCH,' + [string]$cfg.client.proxyGroup))
Write-Text (Join-Path $profilesOut 'Script.js') $script

$profilesMap = @{
    'UID'           = $uid
    'PROFILE_NAME'  = (Q ([string]$cfg.client.profileName))
    'NODE_NAME'     = $node
    'PROXY_GROUP'   = [string]$cfg.client.proxyGroup
    'CLAUDE_GROUP'  = [string]$cfg.client.claudeGroup
    'AI_GROUP'      = [string]$cfg.client.aiGroup
    'UPDATED'       = $epoch
}
$profiles = Render (Join-Path $Templates 'profiles.yaml.tpl') $profilesMap
Write-Text (Join-Path $clientOut 'profiles.yaml') $profiles
Copy-Item -LiteralPath (Join-Path $Templates 'dns_config.yaml') -Destination (Join-Path $clientOut 'dns_config.yaml') -Force

# ---- 生成浏览器配置 --------------------------------------------------------
$mode = [string]$cfg.browser.mode
if ($mode -notin @('clash', 'tunnel')) { throw 'browser.mode 只支持 clash 或 tunnel。' }
$proxyUrl = if ($mode -eq 'tunnel') { 'socks5://127.0.0.1:' + [string]$cfg.browser.tunnelLocalPort } else { 'http://127.0.0.1:' + [string]$cfg.client.mixedPort }
$launcher = [ordered]@{
    '_说明' = '由 scripts/Render-All.ps1 生成；改 config.local.json 后重新生成'
    'ProxyUrl' = $proxyUrl
    'ExpectExitIP' = [string]$cfg.residential.expectedExitIp
    'TargetUrl' = [string]$cfg.browser.targetUrl
    'ProbeUrl' = [string]$cfg.browser.probeUrl
    'ProbeRetries' = 5
    'Tunnel' = [ordered]@{
        'Enabled' = ($mode -eq 'tunnel')
        'SshHostAlias' = [string]$cfg.vps.sshAlias
        'LocalPort' = [int]$cfg.browser.tunnelLocalPort
        'RemoteHost' = '127.0.0.1'
        'RemotePort' = [int]$cfg.browser.tunnelRemotePort
    }
    'Browser' = [ordered]@{ 'Preferred' = [string]$cfg.browser.preferred }
    'Timezone' = [ordered]@{
        'Enabled' = $true
        'Id' = [string]$cfg.browser.timezone
        'Locale' = [string]$cfg.browser.locale
    }
    'Core' = [ordered]@{ 'Managed' = $false }
}
Write-Text (Join-Path $clientOut 'launcher.config.json') ($launcher | ConvertTo-Json -Depth 8)

# ---- 生成 VPS 配置 ---------------------------------------------------------
$vpsMap = @{
    'VPS_PORT'           = [string]$cfg.vps.port
    'VPS_UUID'           = [string]$cfg.vps.uuid
    'VPS_SNI'            = [string]$cfg.vps.sni
    'REALITY_PRIVATE_KEY'= [string]$cfg.vps.realityPrivateKey
    'REALITY_SHORTID'    = [string]$cfg.vps.realityShortId
    'GUEST_PORT'         = [string]$cfg.vps.guest.port
    'GUEST_UUID'         = [string]$cfg.vps.guest.uuid
    'SOCKS_PORT'         = [string]$cfg.browser.tunnelRemotePort
    'RES_HOST'           = [string]$cfg.residential.host
    'RES_PORT'           = [string]$cfg.residential.port
    'RES_USER'           = [string]$cfg.residential.username
    'RES_PASS'           = [string]$cfg.residential.password
}
$vpsText = Render (Join-Path $Templates 'xray.config.json.tpl') $vpsMap
try { $vps = $vpsText | ConvertFrom-Json }
catch { throw ('生成的 Xray 配置不是合法 JSON：' + $_.Exception.Message) }

$resOut = $vps.outbounds | Where-Object { $_.tag -eq 'residential' }
if ($resOut) {
    $resOut.protocol = if ($protocol -eq 'http') { 'http' } else { 'socks' }
    # 住宅代理是 IP 白名单模式（没有用户名）时，socks/http outbound 不能带空的 users
    if ([string]::IsNullOrWhiteSpace([string]$cfg.residential.username)) {
        foreach ($srv in @($resOut.settings.servers)) {
            if ($srv.PSObject.Properties['users']) { $srv.PSObject.Properties.Remove('users') }
        }
    }
}

if (-not $cfg.vps.guest.enabled) {
    $vps.inbounds = @($vps.inbounds | Where-Object { $_.tag -ne 'guest-8443' })
    $vps.routing.rules = @($vps.routing.rules | Where-Object { -not ($_.inboundTag -and (@($_.inboundTag) -contains 'guest-8443')) })
}
Write-Text (Join-Path $vpsOut 'config.json') ($vps | ConvertTo-Json -Depth 30)

# ---- Xray 节点链接 + 二维码（默认生成，手机 / iPad 的 OneXray 扫码用） -------
$nodeLink = 'vless://' + $cfg.vps.uuid + '@' + $cfg.vps.host + ':' + [string]$cfg.vps.port +
    '?encryption=none&flow=xtls-rprx-vision&security=reality&sni=' + [uri]::EscapeDataString([string]$cfg.vps.sni) +
    '&fp=chrome&pbk=' + $cfg.vps.realityPublicKey + '&sid=' + $cfg.vps.realityShortId +
    '&type=tcp&headerType=none#' + [uri]::EscapeDataString($node)
$linkPath = Join-Path $clientOut 'xray-link.txt'
Write-Text $linkPath ($nodeLink + "`n")

$qrPath = Join-Path $clientOut 'xray-qr.png'
try {
    & (Join-Path $Root 'scripts\New-QrPng.ps1') -TextPath $linkPath -Path $qrPath -Scale 8 | Out-Null
    if (-not (Test-Path -LiteralPath $qrPath)) { throw '没有生成 PNG' }
} catch {
    $qrPath = ''
    Write-Warning ('二维码生成失败（xray-link.txt 仍可用）：' + $_.Exception.Message)
}
$qrSummary = '生成失败'
if ($qrPath) { $qrSummary = Split-Path -Leaf $qrPath }

# ---- 摘要（不写密码） ------------------------------------------------------
$summary = @(
    'Clash config build',
    ('VPS            : ' + $cfg.vps.host + ':' + $cfg.vps.port + '  SNI=' + $cfg.vps.sni),
    ('SSH            : ' + $cfg.vps.sshUser + '@' + $cfg.vps.host + ':' + $cfg.vps.sshPort + '  alias=' + $cfg.vps.sshAlias),
    ('Residential    : ' + $cfg.residential.protocol + '://' + $cfg.residential.host + ':' + $cfg.residential.port + '  expected=' + $cfg.residential.expectedExitIp),
    ('Node / groups  : ' + $node + ' / ' + $cfg.client.proxyGroup + ', ' + $cfg.client.claudeGroup + ', ' + $cfg.client.aiGroup),
    ('Browser        : mode=' + $mode + ' preferred=' + $cfg.browser.preferred + ' proxy=' + $proxyUrl),
    ('Node link / QR  : ' + (Split-Path -Leaf $linkPath) + ' / ' + $qrSummary),
    ('Client build   : ' + $clientOut),
    ('VPS build      : ' + $vpsOut),
    ''
) -join [Environment]::NewLine
Write-Text (Join-Path $OutDir 'summary.txt') $summary

Log ('已生成：' + $clientOut)
Log ('节点链接：' + $linkPath)
if ($qrPath) { Log ('节点二维码：' + $qrPath) }
Log ('已生成：' + (Join-Path $vpsOut 'config.json'))
Log '下一步：按 docs/vps.md 部署服务端，然后运行 scripts/Install-All.ps1（管理员）。'
