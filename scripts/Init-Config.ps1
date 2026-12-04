#Requires -Version 5.1
<#
.SYNOPSIS
  用最少的输入生成 config.local.json：UUID / REALITY 参数、住宅出口 IP、城市、时区都由脚本现场生成或探测。

.DESCRIPTION
  先跑 scripts/Add-SshKey.ps1 准备好 `ssh <Alias>`（不再需要密码）。

  本脚本会上传 vps/bootstrap.sh 到 VPS 的 /tmp 并执行一次（只读，不改 VPS 现有配置）：
    - 用 xray 生成 UUID、REALITY 密钥对、shortId；
    - 让静态住宅代理访问 ipinfo.io，拿到真实出口 IP / 城市 / 国家；
    - 打印当前 VPS 的出口 IP。
  然后把结果和默认值写进 config.local.json，并自动跑 Test-Config.ps1。

  不打印密码；临时凭据文件在 VPS 上权限 600，读完即删。

  默认会给 iPad 生成独立 UUID（Render 时出 ipad-link.txt + ipad-qr.png）；不要 iPad 加 -NoIpad。
  默认会开启 Hysteria2（QUIC/UDP）入口：随机密码 + 由 VPS IP 推出的证书域名（sslip.io），
  Render 时出 sing-box.json / hy2-link.txt / hy2-qr.png；不要 HY2 加 -NoHy2。
  -InstallXray 会顺带安装 Hysteria2 依赖（certbot + sing-box）。
  默认路由模式是 split：分流（Claude / OpenAI / Gemini / Google 系与专用浏览器隧道入口走住宅，YouTube 与其余由 VPS 直出，客户端国内直连）；
  需要服务器端全量住宅（VPS 所有出站都走 residential）时，加 -RoutingMode full。
  想改默认值：-Sni / -Guest / -NoIpad / -NoHy2 / -ResProtocol / -RoutingMode / -ExpectedExitIp / -OutPath。
  退出码：0 = 配置已生成并通过校验；1 = 失败（看红色输出）。

.EXAMPLE
  .\scripts\Init-Config.ps1 -VpsHost 192.0.2.10 `
      -ResHost gate.example.com -ResPort 8000 -ResUser user1 -ResPass 'pass1' -InstallXray

.EXAMPLE
  .\scripts\Init-Config.ps1 -DiscoveryPath .\discovery.json `
      -VpsHost 192.0.2.10 -ResHost gate.example.com -ResPort 8000 -ResUser user1 -ResPass 'pass1'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$VpsHost,
    [string]$SshUser = 'root',
    [int]$SshPort = 22,
    [string]$SshAlias = 'clash-vps',
    [string]$SshKeyPath = '',

    [Parameter(Mandatory = $true)][string]$ResHost,
    [int]$ResPort = 1080,
    [string]$ResUser = '',
    [string]$ResPass = '',
    [ValidateSet('socks5', 'http')][string]$ResProtocol = 'socks5',

    [string]$Sni = 'www.microsoft.com',
    [ValidateSet('split', 'full')][string]$RoutingMode = 'split',
    [switch]$Guest,
    [switch]$NoIpad,
    [switch]$NoHy2,
    [switch]$InstallXray,
    [string]$ExpectedExitIp = '',

    [string]$DiscoveryPath = '',
    [string]$OutPath = '',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Log([string]$m) { Write-Host ('[init] ' + $m) }
function Die([string]$m) { throw ('[init] ' + $m) }

# 在 $ErrorActionPreference='Stop' 下，原生命令写 stderr 会被 PowerShell 5.1 当成终止错误；
# 统一在这里临时放宽，拿到退出码和合并后的输出。
function Invoke-Native {
    param([string]$Exe, [string[]]$Arguments)
    $eap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $Exe @Arguments 2>&1
        return [pscustomobject]@{ Code = $LASTEXITCODE; Text = ($out | Out-String) }
    } finally {
        $ErrorActionPreference = $eap
    }
}

if (-not $OutPath) { $OutPath = Join-Path $Root 'config.local.json' }
if (-not $SshKeyPath) {
    $homeDir = $env:USERPROFILE
    if (-not $homeDir) { $homeDir = [Environment]::GetFolderPath('UserProfile') }
    $SshKeyPath = Join-Path $homeDir '.ssh\id_ed25519_clash'
}
$SshKeyPath = $SshKeyPath.Replace('\', '/')

# ---- 0) 输入校验 ------------------------------------------------------------
if ($VpsHost -match '^203\.0\.113\.|^198\.51\.100\.') { Die ('-VpsHost 还是文档示例：' + $VpsHost) }
if ($ResHost -match '^198\.51\.100\.|^203\.0\.113\.') { Die ('-ResHost 还是文档示例：' + $ResHost) }
if ($ResPass -match "[\r\n]") { Die '-ResPass 里不能有换行' }
if ($ExpectedExitIp -and $ExpectedExitIp -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { Die ('-ExpectedExitIp 不是 IPv4：' + $ExpectedExitIp) }
if ($VpsHost -notmatch '^[A-Za-z0-9.:-]+$') { Die ('-VpsHost 不合法：' + $VpsHost) }
if ($ResHost -notmatch '^[A-Za-z0-9.-]+$') { Die ('-ResHost 不合法：' + $ResHost) }
if ($Sni -notmatch '^[A-Za-z0-9.-]+$') { Die ('-Sni 不合法：' + $Sni) }
if ($SshAlias -notmatch '^[A-Za-z0-9._-]+$') { Die ('-SshAlias 不合法：' + $SshAlias) }
if ((Test-Path -LiteralPath $OutPath) -and -not $Force) {
    Die ('已存在：' + $OutPath + '。确认要覆盖就加 -Force（会丢旧密钥配置）。')
}

# ---- 1) 采集：远程探测或读 JSON --------------------------------------------
function Invoke-RemoteDiscovery {
    $ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $ssh) { $ssh = Get-Command ssh -ErrorAction SilentlyContinue }
    if (-not $ssh) { Die '找不到 ssh.exe：先装 OpenSSH 客户端，或加 -DiscoveryPath。' }
    $scp = Get-Command scp.exe -ErrorAction SilentlyContinue
    if (-not $scp) { $scp = Get-Command scp -ErrorAction SilentlyContinue }
    if (-not $scp) { Die '找不到 scp.exe：先装 OpenSSH 客户端，或加 -DiscoveryPath。' }

    $probeArgs = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '-o', 'StrictHostKeyChecking=accept-new', $SshAlias, 'echo INIT_OK')
    $probe = Invoke-Native $ssh.Source $probeArgs
    if ($probe.Code -ne 0 -or -not ($probe.Text -match 'INIT_OK')) {
        Die ('ssh ' + $SshAlias + ' 不通。先运行：.\scripts\Add-SshKey.ps1 -VpsHost ' + $VpsHost + ' -SshUser ' + $SshUser + ' -SshPort ' + $SshPort)
    }

    $bootstrap = Join-Path $Root 'vps\bootstrap.sh'
    if (-not (Test-Path -LiteralPath $bootstrap)) { Die ('缺少 vps\bootstrap.sh：' + $bootstrap) }

    function QuoteBash([string]$v) { return "'" + $v.Replace("'", "'\''") + "'" }
    $envText = @(
        ('RES_PROTOCOL=' + (QuoteBash $ResProtocol)),
        ('RES_HOST=' + (QuoteBash $ResHost)),
        ('RES_PORT=' + (QuoteBash ([string]$ResPort))),
        ('RES_USER=' + (QuoteBash $ResUser)),
        ('RES_PASS=' + (QuoteBash $ResPass))
    ) -join "`n"

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('clash-init-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    try {
        $localEnv = Join-Path $tmp 'bootstrap.env'
        [IO.File]::WriteAllText($localEnv, $envText + "`n", $Utf8NoBom)

        & $scp.Source -q -P $SshPort $bootstrap ($SshAlias + ':/tmp/clash-bootstrap.sh')
        if ($LASTEXITCODE -ne 0) { Die '上传 bootstrap.sh 失败（scp）。' }
        & $scp.Source -q -P $SshPort $localEnv ($SshAlias + ':/tmp/clash-bootstrap.env')
        if ($LASTEXITCODE -ne 0) { Die '上传凭据文件失败（scp）。' }

        $flag = ''
        if ($InstallXray) { $flag = ' --install-xray' }
        if (-not $NoHy2) { $flag = $flag + ' --install-hy2' }
        $remote = 'bash /tmp/clash-bootstrap.sh /tmp/clash-bootstrap.env' + $flag + '; rc=$?; rm -f /tmp/clash-bootstrap.sh /tmp/clash-bootstrap.env; exit $rc'
        Log '在 VPS 上生成 REALITY 参数并测试住宅出口（约 10-30 秒）'
        $runArgs = @('-o', 'BatchMode=yes', $SshAlias, $remote)
        $run = Invoke-Native $ssh.Source $runArgs
        $text = $run.Text
        $m = [regex]::Match($text, '(?s)===CLASH-BOOTSTRAP-JSON===\s*(\{.*\})\s*===END===')
        if (-not $m.Success) { Die ("VPS 上的探测没有返回结果：`n" + $text.Trim()) }
        try { return ($m.Groups[1].Value | ConvertFrom-Json) }
        catch { Die ("VPS 返回的 JSON 解析失败：" + $_.Exception.Message) }
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        # 失败时也别把凭据文件留在 VPS 的 /tmp
        $cleanupArgs = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=5', $SshAlias, 'rm -f /tmp/clash-bootstrap.sh /tmp/clash-bootstrap.env')
        try { Invoke-Native $ssh.Source $cleanupArgs | Out-Null } catch { }
    }
}

if ($DiscoveryPath) {
    if (-not (Test-Path -LiteralPath $DiscoveryPath)) { Die ('找不到 -DiscoveryPath：' + $DiscoveryPath) }
    Log ('使用探测结果：' + $DiscoveryPath)
    $raw = Get-Content -LiteralPath $DiscoveryPath -Raw -Encoding UTF8
    $m = [regex]::Match($raw, '(?s)===CLASH-BOOTSTRAP-JSON===\s*(\{.*\})\s*===END===')
    if ($m.Success) { $raw = $m.Groups[1].Value }
    try { $disc = $raw | ConvertFrom-Json }
    catch { Die ('探测结果不是合法 JSON：' + $_.Exception.Message) }
} else {
    $disc = Invoke-RemoteDiscovery
}

# ---- 2) 校验探测结果 --------------------------------------------------------
$xrayInstalled = $false
if ($disc.xray -and $disc.xray.installed) { $xrayInstalled = [bool]$disc.xray.installed }
if (-not $xrayInstalled) {
    Die 'VPS 上没有 xray。重跑并加 -InstallXray（执行官方安装脚本），或先按 docs/vps.md 第 1 步装好。'
}
$uuid = [string]$disc.xray.uuid
if ($uuid -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') { Die ('xray uuid 输出不对：' + $uuid) }
if ([string]::IsNullOrWhiteSpace([string]$disc.xray.publicKey) -or [string]::IsNullOrWhiteSpace([string]$disc.xray.privateKey)) {
    Die 'REALITY 密钥为空：VPS 上的 xray x25519 输出格式可能变了，把 bootstrap 的输出发出来。'
}
if ([string]::IsNullOrWhiteSpace([string]$disc.xray.shortId)) { Die 'shortId 为空：VPS 上缺少 openssl。' }

$resReachable = $false
if ($disc.residential -and $disc.residential.reachable) { $resReachable = [bool]$disc.residential.reachable }
$exitIp = [string]$disc.residential.exitIp
if ($ExpectedExitIp) { $exitIp = $ExpectedExitIp }
if (-not $resReachable -and -not $ExpectedExitIp) {
    $why = ''
    if ($disc.residential) { $why = [string]$disc.residential.error }
    Die ('静态住宅代理从 VPS 连不上：' + $why + '。检查 host/port/账密；IP 白名单模式要把 VPS 公网 IP 加白。知道出口 IP 的话可以加 -ExpectedExitIp。')
}
if (-not $resReachable -and $ExpectedExitIp) { Log ('住宅探测失败，按 -ExpectedExitIp 继续：' + $ExpectedExitIp) }

# ---- 3) 时区 / 语言（跟住宅出口城市走） ------------------------------------
function Get-BrowserProfile([string]$country, [string]$city) {
    $tzByCity = @{
        'los angeles' = 'America/Los_Angeles'; 'san jose' = 'America/Los_Angeles'; 'san francisco' = 'America/Los_Angeles'
        'seattle' = 'America/Los_Angeles'; 'portland' = 'America/Los_Angeles'; 'las vegas' = 'America/Los_Angeles'
        'sacramento' = 'America/Los_Angeles'; 'san diego' = 'America/Los_Angeles'
        'phoenix' = 'America/Phoenix'; 'denver' = 'America/Denver'
        'dallas' = 'America/Chicago'; 'houston' = 'America/Chicago'; 'austin' = 'America/Chicago'; 'chicago' = 'America/Chicago'
        'new york' = 'America/New_York'; 'newark' = 'America/New_York'; 'boston' = 'America/New_York'
        'miami' = 'America/New_York'; 'atlanta' = 'America/New_York'; 'washington' = 'America/New_York'; 'ashburn' = 'America/New_York'
        'amsterdam' = 'Europe/Amsterdam'; 'london' = 'Europe/London'; 'frankfurt' = 'Europe/Berlin'; 'berlin' = 'Europe/Berlin'
        'paris' = 'Europe/Paris'; 'tokyo' = 'Asia/Tokyo'; 'osaka' = 'Asia/Tokyo'; 'singapore' = 'Asia/Singapore'
        'seoul' = 'Asia/Seoul'; 'hong kong' = 'Asia/Hong_Kong'; 'taipei' = 'Asia/Taipei'; 'sydney' = 'Australia/Sydney'
    }
    $locByCountry = @{
        'US' = 'en-US'; 'CA' = 'en-CA'; 'GB' = 'en-GB'; 'AU' = 'en-AU'; 'DE' = 'de-DE'; 'NL' = 'nl-NL'
        'FR' = 'fr-FR'; 'JP' = 'ja-JP'; 'KR' = 'ko-KR'; 'SG' = 'en-SG'; 'HK' = 'zh-HK'; 'TW' = 'zh-TW'
    }
    $tz = 'America/Los_Angeles'
    $key = $city.ToLowerInvariant().Trim()
    if ($key -and $tzByCity.ContainsKey($key)) {
        $tz = $tzByCity[$key]
    } else {
        switch ($country.ToUpperInvariant()) {
            'CA' { $tz = 'America/Toronto' }
            'GB' { $tz = 'Europe/London' }
            'NL' { $tz = 'Europe/Amsterdam' }
            'DE' { $tz = 'Europe/Berlin' }
            'FR' { $tz = 'Europe/Paris' }
            'JP' { $tz = 'Asia/Tokyo' }
            'KR' { $tz = 'Asia/Seoul' }
            'SG' { $tz = 'Asia/Singapore' }
            'HK' { $tz = 'Asia/Hong_Kong' }
            'TW' { $tz = 'Asia/Taipei' }
            'AU' { $tz = 'Australia/Sydney' }
        }
    }
    $locale = 'en-US'
    $cc = $country.ToUpperInvariant()
    if ($cc -and $locByCountry.ContainsKey($cc)) { $locale = $locByCountry[$cc] }
    return @{ Timezone = $tz; Locale = $locale }
}

$city = [string]$disc.residential.city
$country = [string]$disc.residential.country
$profile = Get-BrowserProfile $country $city

# ---- 3.5) 浏览器模式：默认隧道；ssh 别名不可用时回退 Clash ---------------
$browserMode = 'tunnel'
if ($DiscoveryPath) {
    $sshCmd = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $sshCmd) { $sshCmd = Get-Command ssh -ErrorAction SilentlyContinue }
    $aliasOk = $false
    if ($sshCmd) {
        $aliasArgs = @('-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', '-o', 'StrictHostKeyChecking=accept-new', $SshAlias, 'exit 0')
        $aliasProbe = Invoke-Native $sshCmd.Source $aliasArgs
        $aliasOk = ($aliasProbe.Code -eq 0)
    }
    if (-not $aliasOk) {
        $browserMode = 'clash'
        Log ('ssh ' + $SshAlias + ' 不可用：专用浏览器回退 Clash 模式（需要隧道就配好别名后改 browser.mode 重新 Render）')
    }
}

# ---- 4) 组装 config.local.json ---------------------------------------------
$cfg = Get-Content -LiteralPath (Join-Path $Root 'config.example.json') -Raw -Encoding UTF8 | ConvertFrom-Json

$cfg.vps.host = $VpsHost
$cfg.vps.publicIp = $VpsHost
if ($disc.publicIp -and ([string]$disc.publicIp) -match '^\d{1,3}(\.\d{1,3}){3}$') { $cfg.vps.publicIp = [string]$disc.publicIp }
$cfg.vps.sshPort = $SshPort
$cfg.vps.sshUser = $SshUser
$cfg.vps.sshKeyPath = $SshKeyPath
$cfg.vps.sshAlias = $SshAlias
$cfg.vps.port = 443
$cfg.vps.uuid = $uuid
$cfg.vps.sni = $Sni
$cfg.vps.realityPublicKey = [string]$disc.xray.publicKey
$cfg.vps.realityPrivateKey = [string]$disc.xray.privateKey
$cfg.vps.realityShortId = [string]$disc.xray.shortId
$cfg.vps.guest.enabled = [bool]$Guest
$cfg.vps.guest.port = 8443
if ($disc.xray.guestUuid) { $cfg.vps.guest.uuid = [string]$disc.xray.guestUuid }
else { $cfg.vps.guest.uuid = [guid]::NewGuid().ToString() }

# iPad / OneXray：默认生成独立 UUID（可单独吊销）；-NoIpad 关掉
$cfg.ipad.enabled = (-not $NoIpad)
$cfg.ipad.email = 'ipad'
$cfg.ipad.name = ''
if (-not $NoIpad) {
    if ($disc.xray.ipadUuid) { $cfg.ipad.uuid = [string]$disc.xray.ipadUuid }
    else { $cfg.ipad.uuid = [guid]::NewGuid().ToString() }
}

# Hysteria2（QUIC/UDP）入口：默认开；-NoHy2 关。
# 密码现场随机生成；证书域名默认由 VPS IP 推出（<ip>.sslip.io 解析到该 IP），不需要自己买域名。
$cfg.hy2.enabled = (-not $NoHy2)
$cfg.hy2.port = 443
$cfg.hy2.altPort = 8443
if (-not $NoHy2) {
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $bytes = New-Object byte[] 18
        $rng.GetBytes($bytes)
        $cfg.hy2.password = [Convert]::ToBase64String($bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=')
    } finally { $rng.Dispose() }
    if ($VpsHost -match '^\d{1,3}(\.\d{1,3}){3}$') {
        $cfg.hy2.certDomain = $VpsHost.Replace('.', '-') + '.sslip.io'
    } else {
        $cfg.hy2.certDomain = ''
    }
    $cfg.hy2.certPath = ''
    $cfg.hy2.keyPath = ''
} else {
    $cfg.hy2.password = ''
    $cfg.hy2.certDomain = ''
}

$cfg.residential.protocol = $ResProtocol
$cfg.residential.host = $ResHost
$cfg.residential.port = $ResPort
$cfg.residential.username = $ResUser
$cfg.residential.password = $ResPass
$cfg.residential.expectedExitIp = $exitIp
$cfg.residential.country = $country.ToUpperInvariant()
$cfg.residential.city = $city
$cfg.residential.udp = $false

# 路由模式：split（默认，分流）/ full（可选，服务器端全量住宅）
if (-not $cfg.PSObject.Properties['routing']) {
    $cfg | Add-Member -NotePropertyName 'routing' -NotePropertyValue ([pscustomobject]@{ mode = 'split' })
}
$cfg.routing.mode = $RoutingMode

$cfg.client.mixedPort = 7897
$cfg.client.controllerPort = 9097
$cfg.client.nodeName = 'VPS'
$cfg.client.claudeGroup = 'Claude'
$cfg.client.aiGroup = 'AI'
$cfg.client.proxyGroup = 'PROXY'
$cfg.client.entryGroup = 'ENTRY'
$cfg.client.profileUid = 'localconfig'
$cfg.client.profileName = 'generated.yaml'

$cfg.browser.enabled = $true
$cfg.browser.mode = $browserMode
$cfg.browser.preferred = 'auto'
$cfg.browser.targetUrl = 'https://claude403.com/check/'
$cfg.browser.probeUrl = 'https://claude.ai/cdn-cgi/trace'
if ($cfg.browser.PSObject.Properties['extraProbeUrl']) {
    $cfg.browser.extraProbeUrl = 'https://static.cloudflareinsights.com/cdn-cgi/trace'
} else {
    $cfg.browser | Add-Member -NotePropertyName 'extraProbeUrl' -NotePropertyValue 'https://static.cloudflareinsights.com/cdn-cgi/trace'
}
$cfg.browser.timezone = $profile.Timezone
$cfg.browser.locale = $profile.Locale

$json = $cfg | ConvertTo-Json -Depth 10
$outDir = Split-Path -Parent $OutPath
if ($outDir -and -not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
[IO.File]::WriteAllText($OutPath, $json + "`n", $Utf8NoBom)
Log ('已写入：' + $OutPath)

# ---- 5) 校验 ----------------------------------------------------------------
$testScript = Join-Path $PSScriptRoot 'Test-Config.ps1'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$testCode = 1
if (Test-Path -LiteralPath $psExe) {
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $testScript -ConfigPath $OutPath
    $testCode = $LASTEXITCODE
} else {
    & $testScript -ConfigPath $OutPath
    if ($?) { $testCode = 0 }
}
if ($testCode -ne 0) { Die '生成的配置没通过 Test-Config，按上面的错误修（不要自己猜着改）。' }

# ---- 6) 摘要 + 下一步 -------------------------------------------------------
$tzNote = ''
if (-not $resReachable -or -not $city) {
    $tzNote = '（没探测到城市，时区按洛杉矶；不对就改 config.local.json 的 browser.timezone）'
}
Write-Host ''
Write-Host '=== 初始化完成 ===' -ForegroundColor Green
Write-Host ('VPS        : ' + $VpsHost + ':443（SSH ' + $SshUser + '@' + $VpsHost + ':' + $SshPort + '，别名 ' + $SshAlias + '）')
Write-Host ('住宅出口   : ' + $exitIp + '  ' + $city + '/' + $cfg.residential.country + '  ' + $ResProtocol + '://' + $ResHost + ':' + $ResPort)
Write-Host ('路由模式   : ' + $(if ($RoutingMode -eq 'full') { 'full（可选全量住宅：所有出站 → 住宅 IP）' } else { 'split（默认分流：Claude/AI/Google 及专用浏览器 → 住宅，其余 VPS 直出）' }))
Write-Host ('浏览器     : ' + $browserMode + ' 模式，' + $profile.Timezone + ' / ' + $profile.Locale + $tzNote)
Write-Host ('访客入口   : ' + $(if ($Guest) { '开（8443）' } else { '关' }))
Write-Host ('iPad/OneXray: ' + $(if ($NoIpad) { '关' } else { '开（独立 UUID；Render 后生成 ipad-link.txt + ipad-qr.png）' }))
Write-Host ('Hysteria2   : ' + $(if ($NoHy2) { '关' } else { '开（UDP 443 + 8443；Render 后生成 hy2-link.txt + sing-box 配置；证书域名 ' + $cfg.hy2.certDomain + '）' }))
Write-Host ''
Write-Host '下一步：' -ForegroundColor Cyan
Write-Host '  .\scripts\Render-All.ps1'
Write-Host ('  scp .\build\vps\config.json ' + $SshAlias + ':/tmp/xray-config.json')
if (-not $NoHy2) { Write-Host ('  scp .\build\vps\sing-box.json ' + $SshAlias + ':/tmp/sing-box.json') }
Write-Host ('  scp .\vps\deploy.sh ' + $SshAlias + ':/tmp/clash-deploy.sh')
Write-Host ('  ssh ' + $SshAlias + ' "bash /tmp/clash-deploy.sh /tmp/xray-config.json' + $(if ($NoHy2) { '' } else { ' /tmp/sing-box.json' }) + '"')
Write-Host '  .\scripts\Install-All.ps1   （管理员 PowerShell）'
exit 0
