#Requires -Version 5.1
<#
.SYNOPSIS
  读取 config.local.json，生成 Clash Verge profile、Script.js、launcher.config.json 和 Xray 服务端配置。
.DESCRIPTION
  只生成 build/ 下的文件，不改系统、不连 VPS。
  默认还会生成 build/client/ipad-link.txt 和 ipad-qr.png（443 入站的独立 iPad UUID，OneXray 扫码用；ipad.enabled=false 可关）。
  默认还会生成 Hysteria2（QUIC/UDP）入口：build/vps/sing-box.json + build/vps/sing-box-hy2.service
  （服务端 sing-box 旁路），以及 build/client/hy2-link.txt + hy2-qr.png（UDP 443/8443 两个客户端入口；hy2.enabled=false 可关）。
  客户端 profile 里会多一个 ENTRY 选择组（VPS / VPS-HY2 / VPS-HY2-8443），Claude/AI/PROXY 都跟随它。
  路由模式由 config.local.json 的 routing.mode 决定（默认 split）：
    split = 分流（默认）：Claude / OpenAI / Gemini / Google 系及专用浏览器隧道入口走住宅，YouTube 与其余由 VPS 直出，客户端国内站点直连；
    full  = 可选服务器端全量住宅：服务端所有出站都转给 residential，客户端只直连本机/局域网，出口 IP 恒为住宅 IP。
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

# ---- 路由模式：split（默认，分流）/ full（可选，服务器端全量住宅） -----------
$routingMode = 'split'
if ($cfg.PSObject.Properties['routing'] -and $cfg.routing -and $cfg.routing.mode) {
    $routingMode = ([string]$cfg.routing.mode).Trim().ToLowerInvariant()
}
if ($routingMode -notin @('split', 'full')) {
    throw ('routing.mode 只支持 split（默认分流）或 full（可选服务器端全量住宅），当前是：' + $routingMode)
}
$isFullRouting = ($routingMode -eq 'full')
# 服务端兜底出站：split = direct（其余流量由 VPS 直出）；full = residential（全量住宅）
$defaultOutbound = if ($isFullRouting) { 'residential' } else { 'direct' }
# YouTube 例外：split 下直出以省住宅流量；full 下也走住宅（全量就是全量）
$youtubeOutbound = if ($isFullRouting) { 'residential' } else { 'direct' }
$routingLabel = if ($isFullRouting) { 'full（可选全量住宅：所有出站 → 住宅 IP）' } else { 'split（默认分流：Claude/AI/Google 及专用浏览器 → 住宅，其余 VPS 直出）' }
if ($cfg.vps.guest -and $cfg.vps.guest.enabled) {
    Req $cfg.vps.guest.port 'vps.guest.port'
    Req $cfg.vps.guest.uuid 'vps.guest.uuid'
}

# iPad / OneXray：默认开，443 入站加一个独立 UUID（可单独吊销）
$ipadEnabled = $false
$ipadEmail = 'ipad'
$ipadName = ''
$ipadUuid = '00000000-0000-4000-8000-000000000003'
if ($cfg.PSObject.Properties['ipad'] -and $cfg.ipad -and $cfg.ipad.enabled) {
    $ipadEnabled = $true
    Req $cfg.ipad.uuid 'ipad.uuid（iPad 要独立 UUID：在 VPS 上执行 xray uuid）'
    if ($cfg.ipad.uuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        throw 'ipad.uuid 不是合法 UUID。'
    }
    if ($cfg.ipad.uuid -eq $cfg.vps.uuid) {
        throw 'ipad.uuid 不能和 vps.uuid 相同：iPad 要用独立 UUID，才能单独吊销。'
    }
    if ($cfg.ipad.email) { $ipadEmail = [string]$cfg.ipad.email }
    if ($cfg.ipad.name) { $ipadName = [string]$cfg.ipad.name }
    $ipadUuid = [string]$cfg.ipad.uuid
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
if (-not $ipadName) { $ipadName = $node + '-iPad' }
$uid = [string]$cfg.client.profileUid
$epoch = [string][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()

# ---- Hysteria2（QUIC/UDP）入口：默认生成；hy2.enabled=false 可关 -----------------
$hy2Enabled = $false
$hy2Port = 443
$hy2AltPort = 8443
$hy2BridgePort = 10080
$hy2Password = ''
$hy2CertDomain = ''
$hy2CertPath = ''
$hy2KeyPath = ''
$hy2NodeName = $node + '-HY2'
$hy2AltNodeName = $node + '-HY2-' + [string]$hy2AltPort
$hy2ProxyBlock = ''
$entryGroup = 'ENTRY'
if ($cfg.client.PSObject.Properties['entryGroup'] -and -not [string]::IsNullOrWhiteSpace([string]$cfg.client.entryGroup)) {
    $entryGroup = [string]$cfg.client.entryGroup
    if ($entryGroup -notmatch '^[A-Za-z0-9_-]+$') { throw 'client.entryGroup 只能包含字母、数字、下划线、短横线。' }
}
if ($cfg.PSObject.Properties['hy2'] -and $cfg.hy2 -and $cfg.hy2.enabled) {
    $hy2Enabled = $true
    Req $cfg.hy2.password 'hy2.password'
    $hy2Password = [string]$cfg.hy2.password
    if ($hy2Password -like 'REPLACE*') {
        throw 'hy2.password 还是 REPLACE 占位符：运行 scripts/Init-Config.ps1 重新生成（随机密码），或手工填一个至少 16 位的密码。'
    }
    if ($hy2Password.Length -lt 12) { throw 'hy2.password 至少 12 位（它就是这个入口的密码）。' }
    if ($cfg.hy2.port) { $hy2Port = [int]$cfg.hy2.port }
    if ($hy2Port -lt 1 -or $hy2Port -gt 65535) { throw 'hy2.port 不是合法端口。' }
    if ($cfg.hy2.altPort) { $hy2AltPort = [int]$cfg.hy2.altPort }
    if ($hy2AltPort -lt 1 -or $hy2AltPort -gt 65535 -or $hy2AltPort -eq $hy2Port) { throw 'hy2.altPort 必须是和 hy2.port 不同的合法端口。' }
    $hy2AltNodeName = $node + '-HY2-' + [string]$hy2AltPort
    $hy2CertDomain = [string]$cfg.hy2.certDomain
    if ([string]::IsNullOrWhiteSpace($hy2CertDomain)) {
        if ([string]$cfg.vps.host -match '^\d{1,3}(\.\d{1,3}){3}$') {
            $hy2CertDomain = ([string]$cfg.vps.host).Replace('.', '-') + '.sslip.io'
        } else {
            throw 'hy2.certDomain 为空：VPS 是域名时请填一个解析到该 VPS 的域名（Let''s Encrypt 证书用）。'
        }
    }
    if ($hy2CertDomain -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$') { throw ('hy2.certDomain 不合法：' + $hy2CertDomain) }
    $hy2CertPath = if ($cfg.hy2.certPath) { [string]$cfg.hy2.certPath } else { '/etc/letsencrypt/live/' + $hy2CertDomain + '/fullchain.pem' }
    $hy2KeyPath = if ($cfg.hy2.keyPath) { [string]$cfg.hy2.keyPath } else { '/etc/letsencrypt/live/' + $hy2CertDomain + '/privkey.pem' }

    # 客户端 mihomo 的两个 Hysteria2 节点（UDP 443 主 / UDP 8443 备）
    $nodeLines = New-Object System.Collections.ArrayList
    [void]$nodeLines.Add('  # ---------------- 入口 2/3：Hysteria2（QUIC/UDP；蜂窝/丢包网络用） ----------------')
    foreach ($pair in @(@($hy2NodeName, $hy2Port), @($hy2AltNodeName, $hy2AltPort))) {
        [void]$nodeLines.Add('  - name: "' + $pair[0] + '"')
        [void]$nodeLines.Add('    type: hysteria2')
        [void]$nodeLines.Add('    server: ' + (Q ([string]$cfg.vps.host)))
        [void]$nodeLines.Add('    port: ' + [string]$pair[1])
        [void]$nodeLines.Add('    password: ' + (Q $hy2Password))
        [void]$nodeLines.Add('    sni: ' + (Q $hy2CertDomain))
        [void]$nodeLines.Add('    alpn: ["h3"]')
        [void]$nodeLines.Add('')
    }
    $hy2ProxyBlock = ($nodeLines -join "`n")
}
$entryMembers = if ($hy2Enabled) { '"' + $node + '", "' + $hy2NodeName + '", "' + $hy2AltNodeName + '"' } else { '"' + $node + '"' }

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
    'ENTRY_GROUP'     = $entryGroup
    'ENTRY_MEMBERS'   = $entryMembers
    'HY2_PROXY_BLOCK' = $hy2ProxyBlock
    'ROUTING_MODE'    = $routingMode
}
$mihomo = Render (Join-Path $Templates 'mihomo.yaml.tpl') $mihomoMap
Write-Text (Join-Path $profilesOut ($uid + '.yaml')) $mihomo

$script = Render (Join-Path $Templates 'Script.js') @{
    'NODE_NAME'     = $node
    'CLAUDE_GROUP'  = [string]$cfg.client.claudeGroup
    'AI_GROUP'      = [string]$cfg.client.aiGroup
    'PROXY_GROUP'   = [string]$cfg.client.proxyGroup
    'ENTRY_GROUP'   = $entryGroup
    'ENTRY_MEMBERS' = $entryMembers
    'ROUTING_MODE'  = $routingMode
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
    'ENTRY_GROUP'   = $entryGroup
    'UPDATED'       = $epoch
}
$profiles = Render (Join-Path $Templates 'profiles.yaml.tpl') $profilesMap
Write-Text (Join-Path $clientOut 'profiles.yaml') $profiles
$dnsGroup = if ($isFullRouting) { [string]$cfg.client.proxyGroup } else { [string]$cfg.client.claudeGroup }
$dnsConfig = Render (Join-Path $Templates 'dns_config.yaml') @{ 'DNS_GROUP' = $dnsGroup }
Write-Text (Join-Path $clientOut 'dns_config.yaml') $dnsConfig

# ---- 生成浏览器配置 --------------------------------------------------------
$mode = [string]$cfg.browser.mode
if ($mode -notin @('clash', 'tunnel')) { throw 'browser.mode 只支持 clash 或 tunnel。' }
$proxyUrl = if ($mode -eq 'tunnel') { 'socks5://127.0.0.1:' + [string]$cfg.browser.tunnelLocalPort } else { 'http://127.0.0.1:' + [string]$cfg.client.mixedPort }
$extraProbeUrl = 'https://static.cloudflareinsights.com/cdn-cgi/trace'
if ($cfg.browser.PSObject.Properties['extraProbeUrl']) {
    $extraProbeUrl = [string]$cfg.browser.extraProbeUrl
}
$launcher = [ordered]@{
    '_说明' = '由 scripts/Render-All.ps1 生成；改 config.local.json 后重新生成'
    'ProxyUrl' = $proxyUrl
    'ExpectExitIP' = [string]$cfg.residential.expectedExitIp
    'TargetUrl' = [string]$cfg.browser.targetUrl
    'ProbeUrl' = [string]$cfg.browser.probeUrl
    'ExtraProbeUrl' = $extraProbeUrl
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
    'IPAD_UUID'          = $ipadUuid
    'IPAD_EMAIL'         = $ipadEmail
    'SOCKS_PORT'         = [string]$cfg.browser.tunnelRemotePort
    'HY2_BRIDGE_PORT'    = [string]$hy2BridgePort
    'RES_HOST'           = [string]$cfg.residential.host
    'RES_PORT'           = [string]$cfg.residential.port
    'RES_USER'           = [string]$cfg.residential.username
    'RES_PASS'           = [string]$cfg.residential.password
    'ROUTING_MODE'       = $routingMode
    'DEFAULT_OUTBOUND'   = $defaultOutbound
    'YT_OUTBOUND'        = $youtubeOutbound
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

# 关掉 iPad 时，把 443 入站里的 ipad 客户端删掉（模板里始终有这个占位客户端）
if (-not $ipadEnabled) {
    foreach ($ib in @($vps.inbounds | Where-Object { $_.tag -eq 'vless-reality-443' })) {
        $ib.settings.clients = @($ib.settings.clients | Where-Object { $_.email -ne $ipadEmail })
    }
}
Write-Text (Join-Path $vpsOut 'config.json') ($vps | ConvertTo-Json -Depth 30)

# ---- iPad / OneXray：链接 + 二维码（默认生成，独立 UUID） -------------------
$ipadLinkPath = ''
$ipadQrPath = ''
if ($ipadEnabled) {
    $ipadLinkPath = Join-Path $clientOut 'ipad-link.txt'
    $ipadLink = 'vless://' + $ipadUuid + '@' + $cfg.vps.host + ':' + [string]$cfg.vps.port +
        '?encryption=none&flow=xtls-rprx-vision&security=reality&sni=' + [uri]::EscapeDataString([string]$cfg.vps.sni) +
        '&fp=chrome&pbk=' + $cfg.vps.realityPublicKey + '&sid=' + $cfg.vps.realityShortId +
        '&type=tcp&headerType=none#' + [uri]::EscapeDataString($ipadName)
    Write-Text $ipadLinkPath ($ipadLink + "`n")

    $ipadQrPath = Join-Path $clientOut 'ipad-qr.png'
    try {
        & (Join-Path $Root 'scripts\New-QrPng.ps1') -TextPath $ipadLinkPath -Path $ipadQrPath -Scale 10 | Out-Null
        if (-not (Test-Path -LiteralPath $ipadQrPath)) { throw '没有生成 PNG' }
    } catch {
        $ipadQrPath = ''
        Write-Warning ('iPad 二维码生成失败（ipad-link.txt 仍可用）：' + $_.Exception.Message)
    }
}

# ---- Hysteria2 服务端配置（sing-box 旁路）+ 链接 / 二维码 -------------------
$hy2LinkPath = ''
$hy2QrPath = ''
$hy2ServicePath = ''
$singBoxPath = ''
if ($hy2Enabled) {
    $sbMap = @{
        'HY2_PORT'        = [string]$hy2Port
        'HY2_ALT_PORT'    = [string]$hy2AltPort
        'HY2_PASSWORD'    = $hy2Password
        'HY2_CERT_DOMAIN' = $hy2CertDomain
        'HY2_CERT_PATH'   = $hy2CertPath
        'HY2_KEY_PATH'    = $hy2KeyPath
        'HY2_BRIDGE_PORT' = [string]$hy2BridgePort
    }
    $sbText = Render (Join-Path $Templates 'sing-box.hy2.json.tpl') $sbMap
    try { $null = $sbText | ConvertFrom-Json } catch { throw ('生成的 sing-box 配置不是合法 JSON：' + $_.Exception.Message) }
    $singBoxPath = Join-Path $vpsOut 'sing-box.json'
    Write-Text $singBoxPath $sbText
    $hy2ServicePath = Join-Path $vpsOut 'sing-box-hy2.service'
    Copy-Item -LiteralPath (Join-Path $Templates 'sing-box-hy2.service') -Destination $hy2ServicePath -Force

    $hy2LinkPath = Join-Path $clientOut 'hy2-link.txt'
    $escPass = [uri]::EscapeDataString($hy2Password)
    $escSni = [uri]::EscapeDataString($hy2CertDomain)
    $l1 = 'hysteria2://' + $escPass + '@' + $cfg.vps.host + ':' + [string]$hy2Port + '/?sni=' + $escSni + '&alpn=h3#' + [uri]::EscapeDataString($hy2NodeName)
    $l2 = 'hysteria2://' + $escPass + '@' + $cfg.vps.host + ':' + [string]$hy2AltPort + '/?sni=' + $escSni + '&alpn=h3#' + [uri]::EscapeDataString($hy2AltNodeName)
    Write-Text $hy2LinkPath ($l1 + "`n" + $l2 + "`n")

    $hy2QrPath = Join-Path $clientOut 'hy2-qr.png'
    try {
        & (Join-Path $Root 'scripts\New-QrPng.ps1') -Text $l1 -Path $hy2QrPath -Scale 8 | Out-Null
        if (-not (Test-Path -LiteralPath $hy2QrPath)) { throw '没有生成 PNG' }
    } catch {
        $hy2QrPath = ''
        Write-Warning ('Hysteria2 二维码生成失败（hy2-link.txt 仍可用）：' + $_.Exception.Message)
    }
}

# ---- 摘要（不写密码） ------------------------------------------------------
$ipadSummary = '关闭'
if ($ipadEnabled) {
    $ipadSummary = $ipadName + '  ' + (Split-Path -Leaf $ipadLinkPath)
    if ($ipadQrPath) { $ipadSummary = $ipadSummary + ' / ' + (Split-Path -Leaf $ipadQrPath) }
    else { $ipadSummary = $ipadSummary + ' / 二维码失败' }
}
$hy2Summary = '关闭'
if ($hy2Enabled) {
    $hy2Summary = $hy2NodeName + ' udp/' + [string]$hy2Port + ' + ' + $hy2AltNodeName + ' udp/' + [string]$hy2AltPort + '  ' + (Split-Path -Leaf $hy2LinkPath)
    if ($hy2QrPath) { $hy2Summary = $hy2Summary + ' / ' + (Split-Path -Leaf $hy2QrPath) }
}
$summary = @(
    'Clash config build',
    ('VPS            : ' + $cfg.vps.host + ':' + $cfg.vps.port + '  SNI=' + $cfg.vps.sni),
    ('SSH            : ' + $cfg.vps.sshUser + '@' + $cfg.vps.host + ':' + $cfg.vps.sshPort + '  alias=' + $cfg.vps.sshAlias),
    ('Residential    : ' + $cfg.residential.protocol + '://' + $cfg.residential.host + ':' + $cfg.residential.port + '  expected=' + $cfg.residential.expectedExitIp),
    ('Routing        : ' + $routingLabel + '  服务端兜底出站=' + $defaultOutbound + '  YouTube=' + $youtubeOutbound),
    ('Node / groups  : ' + $node + ' / ' + $cfg.client.proxyGroup + ', ' + $entryGroup + ', ' + $cfg.client.claudeGroup + ', ' + $cfg.client.aiGroup),
    ('Browser        : mode=' + $mode + ' preferred=' + $cfg.browser.preferred + ' proxy=' + $proxyUrl),
    ('iPad / OneXray  : ' + $ipadSummary),
    ('HY2 / ENTRY     : ' + $hy2Summary),
    ('Client build   : ' + $clientOut),
    ('VPS build      : ' + $vpsOut),
    ''
) -join [Environment]::NewLine
Write-Text (Join-Path $OutDir 'summary.txt') $summary

Log ('已生成：' + $clientOut)
if ($ipadEnabled) {
    Log ('iPad 链接：' + $ipadLinkPath)
    if ($ipadQrPath) { Log ('iPad 二维码：' + $ipadQrPath) }
}
if ($hy2Enabled) {
    Log ('Hysteria2 链接：' + $hy2LinkPath)
    if ($hy2QrPath) { Log ('Hysteria2 二维码：' + $hy2QrPath) }
    Log ('sing-box 配置：' + $singBoxPath + '（另附 sing-box-hy2.service）')
}
Log ('已生成：' + (Join-Path $vpsOut 'config.json'))
Log ('路由模式：' + $routingLabel + '（改 config.local.json 的 routing.mode 后要重新 Render，服务端与客户端一起换）')
Log '下一步：按 docs/vps.md 部署服务端（Xray + sing-box/HY2），然后运行 scripts/Install-All.ps1（管理员）。'
