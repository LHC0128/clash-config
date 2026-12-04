<#
.SYNOPSIS
  专用浏览器启动器：开一个独立 profile 的 Chromium 浏览器，全部流量强制走指定代理，
  出口 IP 对不上就拒绝启动；运行中一旦发现非代理流量，先断代理再关浏览器。

.DESCRIPTION
  代理入口、期望出口 IP、目标站点、探针 URL 全部来自 launcher.config.json，
  脚本内不含任何默认值；缺项或格式不对直接报错退出，绝不放行。

.PARAMETER CheckOnly
  只做预检（代理端口 → 出口 IP → 浏览器探测），不启动浏览器。

.PARAMETER ResetProfile
  启动前清空当前浏览器的专用 profile 目录。

.PARAMETER TestBypass
  仅调试：故意不带 --proxy-server 启动，用来验证看门狗能在秒级抓到泄漏。

.PARAMETER UseBrowser
  auto / ego / chrome / edge / brave；auto 按 ego lite → Chrome → Edge → Brave 取第一个存在的。

.PARAMETER InstallShortcut
  在桌面创建「专用浏览器」快捷方式后退出。

.PARAMETER ConfigPath
  指定配置文件；默认用脚本同目录的 launcher.config.json。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\Start-ClaudeBrowser.ps1 -CheckOnly
  powershell -ExecutionPolicy Bypass -File .\Start-ClaudeBrowser.ps1 https://example.com/
#>
[CmdletBinding()]
param(
    [switch]$CheckOnly,
    [switch]$DeepCheck,
    [switch]$ResetProfile,
    [switch]$TestBypass,
    [ValidateSet('auto', 'ego', 'chrome', 'edge', 'brave')][string]$UseBrowser = 'auto',
    [switch]$InstallShortcut,
    [string]$ConfigPath = '',
    [Parameter(ValueFromRemainingArguments = $true)][string[]]$Url
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Root        = $PSScriptRoot
$script:RuntimeDir  = Join-Path $script:Root 'runtime'
$script:LogDir      = Join-Path $script:Root 'logs'
$script:LogFile     = Join-Path $script:LogDir 'launcher.log'
$script:SessionPath = Join-Path $script:RuntimeDir 'web-session.json'
$script:MutexName   = 'Local\DedicatedBrowser-Launcher'
$script:AgentScript = Join-Path $script:Root 'web-tz-agent.ps1'

# ---------------------------------------------------------------- 基础工具

function Sanitize-Text([string]$Text) {
    if (-not $Text) { return '' }
    # 隐去代理地址里的账号密码
    return ($Text -replace '(?i)(\w+://)[^@/\s]+@', '$1***@')
}

function Write-Log([string]$Message) {
    try {
        if (-not (Test-Path -LiteralPath $script:LogDir)) { New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null }
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + (Sanitize-Text $Message)
        [IO.File]::AppendAllText($script:LogFile, $line + "`r`n", (New-Object Text.UTF8Encoding($false)))
        # 简单截断，避免日志无限长大
        $item = Get-Item -LiteralPath $script:LogFile -ErrorAction SilentlyContinue
        if ($item -and $item.Length -gt 512KB) {
            $tail = @(Get-Content -LiteralPath $script:LogFile -Tail 2000 -ErrorAction SilentlyContinue)
            [IO.File]::WriteAllText($script:LogFile, (($tail -join "`r`n") + "`r`n"), (New-Object Text.UTF8Encoding($false)))
        }
    } catch { }
}

function Show-Message([string]$Text) {
    try {
        (New-Object -ComObject WScript.Shell).Popup($Text, 0, '专用浏览器', 16) | Out-Null
    } catch {
        Write-Host $Text -ForegroundColor Red
    }
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-IsLoopbackAddress([string]$Address) {
    if ([string]::IsNullOrWhiteSpace($Address)) { return $false }
    if ($Address -ieq 'localhost' -or $Address -eq '::1') { return $true }
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($Address, [ref]$ip)) { return $false }
    if ($ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetworkV6 -and $ip.IsIPv4MappedToIPv6) {
        $ip = $ip.MapToIPv4()
    }
    return [Net.IPAddress]::IsLoopback($ip)
}

function Test-PortOpen([int]$Port, [int]$TimeoutMs = 800) {
    $client = New-Object Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

function Get-FreeTcpPort {
    $listener = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        return ([Net.IPEndPoint]$listener.LocalEndpoint).Port
    } finally {
        $listener.Stop()
    }
}

function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $p = $Object.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# ---------------------------------------------------------------- 配置

function Read-LauncherConfig {
    $path = $ConfigPath
    if (-not $path) { $path = Join-Path $script:Root 'launcher.config.json' }
    if (-not (Test-Path -LiteralPath $path)) {
        throw ("配置文件不存在：{0}`n所有取值都必须显式提供，脚本不提供默认值。" -f $path)
    }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        $cfg = $raw | ConvertFrom-Json
    } catch {
        throw ('配置文件无法解析（需要 UTF-8 JSON）：' + $_.Exception.Message)
    }

    $missing = @()
    foreach ($key in @('ProxyUrl', 'ExpectExitIP', 'TargetUrl', 'ProbeUrl')) {
        $value = Get-Prop $cfg $key
        if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { $missing += $key }
    }
    if ($missing.Count -gt 0) {
        throw ("配置缺少必填项：{0}`n请在 {1} 里补齐（脚本不给默认值）。" -f ($missing -join '、'), $path)
    }

    $proxy = [string]$cfg.ProxyUrl
    if ($proxy -notmatch '^(https?|socks5h?|socks4a?)://([^@/\s]+@)?[^:/\s]+:\d{1,5}/?$') {
        throw ("ProxyUrl 格式不对：{0}`n示例：http://127.0.0.1:7897 或 socks5://127.0.0.1:7897" -f $proxy)
    }

    $expect = ([string]$cfg.ExpectExitIP).Trim()
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($expect, [ref]$ip)) {
        throw ("ExpectExitIP 不是合法 IP：{0}" -f $expect)
    }

    foreach ($key in @('TargetUrl', 'ProbeUrl')) {
        $value = [string](Get-Prop $cfg $key)
        if ($value -notmatch '^https?://') { throw ("{0} 必须是 http/https 地址：{1}" -f $key, $value) }
    }

    $cfg | Add-Member -NotePropertyName '_Path' -NotePropertyValue $path -Force
    return $cfg
}

function Get-ConfigValue($Config, [string]$Key, $Fallback) {
    $v = Get-Prop $Config $Key
    if ($null -eq $v) { return $Fallback }
    return $v
}

# ---------------------------------------------------------------- 浏览器

function Get-Browser {
    param([string]$Preferred)

    $candidates = @(
        [pscustomobject]@{ Key = 'ego'; Name = 'ego lite'; Process = 'ego.exe'; Dir = 'profile-ego'
            Paths = @(
                (Join-Path $env:ProgramFiles 'Citro Labs\ego lite\Application\ego.exe'),
                (Join-Path $env:LOCALAPPDATA 'Programs\ego lite\Application\ego.exe')) },
        [pscustomobject]@{ Key = 'chrome'; Name = 'Chrome'; Process = 'chrome.exe'; Dir = 'profile-chrome'
            Paths = @(
                (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
                (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
                (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe')) },
        [pscustomobject]@{ Key = 'edge'; Name = 'Edge'; Process = 'msedge.exe'; Dir = 'profile-edge'
            Paths = @(
                (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
                (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe')) },
        [pscustomobject]@{ Key = 'brave'; Name = 'Brave'; Process = 'brave.exe'; Dir = 'profile-brave'
            Paths = @(
                (Join-Path $env:ProgramFiles 'BraveSoftware\Brave-Browser\Application\brave.exe'),
                (Join-Path ${env:ProgramFiles(x86)} 'BraveSoftware\Brave-Browser\Application\brave.exe')) }
    )

    foreach ($item in $candidates) {
        if ($Preferred -ne 'auto' -and $item.Key -ne $Preferred) { continue }
        foreach ($p in $item.Paths) {
            if ($p -and (Test-Path -LiteralPath $p)) {
                $version = ''
                try { $version = [string](Get-Item -LiteralPath $p).VersionInfo.ProductVersion } catch { }
                return [pscustomobject]@{
                    Key     = $item.Key
                    Name    = $item.Name
                    Path    = $p
                    Process = $item.Process
                    Version = $version
                    Profile = (Join-Path (Join-Path $script:Root 'profiles') $item.Dir)
                }
            }
        }
    }

    if ($Preferred -ne 'auto') { throw ("没有找到指定的浏览器：{0}" -f $Preferred) }
    throw '没有找到 Chrome / Edge / Brave，无法启动专用浏览器。'
}

# ---------------------------------------------------------------- 出口 IP

function Get-IpFromBody([string]$Body) {
    if (-not $Body) { return '' }
    # 1) Cloudflare trace 之类：ip=1.2.3.4
    $m = [regex]::Match($Body, '(?m)^\s*ip=([0-9a-fA-F:.]+)\s*$')
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    # 2) 纯 IP 响应（ipify / ifconfig.me 之类）
    $t = $Body.Trim()
    if ($t -match '^\d{1,3}(\.\d{1,3}){3}$') { return $t }
    if ($t -match '^[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){2,7}$') { return $t }
    # 3) 正文里任意一个 IPv4
    $m2 = [regex]::Match($Body, '\b(\d{1,3}(?:\.\d{1,3}){3})\b')
    if ($m2.Success) { return $m2.Groups[1].Value }
    return ''
}

function Invoke-ProxyHttpGet([string]$ProxyUrl, [string]$Url, [int]$TimeoutMs = 8000) {
    $scheme = ([regex]::Match($ProxyUrl, '^([a-z0-9]+)://')).Groups[1].Value
    if ($scheme -match '^socks') {
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (-not (Test-Path -LiteralPath $curl)) { throw 'socks 代理需要 curl.exe，但没找到。' }
        # socks5h = 让代理解析域名，跟浏览器 socks5 的行为保持一致
        $socksUrl = $ProxyUrl -replace '^socks5://', 'socks5h://'
        $out = & $curl -s -m ([int]($TimeoutMs / 1000)) --proxy $socksUrl $Url 2>$null
        return (($out | Out-String).Trim())
    }

    [Net.ServicePointManager]::SecurityProtocol = 'Tls12,Tls13'
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.Proxy = New-Object Net.WebProxy($ProxyUrl, $false)
    $request.Timeout = $TimeoutMs
    $request.ReadWriteTimeout = $TimeoutMs
    $request.KeepAlive = $false
    $request.UserAgent = 'DedicatedBrowser/1.0'
    $response = $null
    $reader = $null
    try {
        $response = $request.GetResponse()
        $reader = New-Object IO.StreamReader($response.GetResponseStream())
        return $reader.ReadToEnd()
    } finally {
        if ($reader) { $reader.Dispose() }
        if ($response) { $response.Dispose() }
        $request.Abort()
    }
}

function Get-ExitIp([string]$ProxyUrl, [string]$ProbeUrl) {
    $body = Invoke-ProxyHttpGet -ProxyUrl $ProxyUrl -Url $ProbeUrl
    $ipText = Get-IpFromBody $body
    if (-not $ipText) { throw ('探针没有返回可识别的 IP：' + (Sanitize-Text $body.Substring(0, [Math]::Min(120, $body.Length)))) }
    return $ipText
}

# ---------------------------------------------------------------- 进程

function Get-ProfileProcesses([string]$Profile) {
    $result = @()
    foreach ($p in @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)) {
        if ($p.CommandLine -and $p.CommandLine.IndexOf($Profile, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $result += $p }
    }
    return $result
}

function Get-ProcessSnapshot([string]$Profile) {
    $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    $members = New-Object 'System.Collections.Generic.HashSet[int]'
    $mains = @()

    foreach ($p in $all) {
        if (-not $p.CommandLine) { continue }
        if ($p.CommandLine.IndexOf($Profile, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        [void]$members.Add([int]$p.ProcessId)
        if ($p.CommandLine -notmatch '--type=') { $mains += $p }
    }

    # 父进程 BFS，覆盖渲染/GPU/crashpad 等不带 profile 路径的子进程
    $changed = $true
    while ($changed) {
        $changed = $false
        foreach ($p in $all) {
            if ($members.Contains([int]$p.ParentProcessId) -and -not $members.Contains([int]$p.ProcessId)) {
                [void]$members.Add([int]$p.ProcessId)
                $changed = $true
            }
        }
    }

    return [pscustomobject]@{ Mains = $mains; Members = $members }
}

function Stop-ProfileProcesses([string]$Profile) {
    $snap = Get-ProcessSnapshot $Profile
    $killed = 0
    foreach ($id in @($snap.Members)) {
        if ($id -eq $PID) { continue }
        try { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue; $killed++ } catch { }
    }
    return $killed
}

function Test-ProxyInUseByOthers([int]$ProxyPort, $Tree) {
    # 除浏览器进程树之外，是否还有别的进程连着这个代理端口
    $others = @()
    foreach ($c in @(Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
        if ([int]$c.RemotePort -ne $ProxyPort) { continue }
        if ($c.State -in @('Listen', 'Bound', 'Closed', 'DeleteTCB')) { continue }
        if (-not (Test-IsLoopbackAddress ([string]$c.RemoteAddress))) { continue }
        $owner = [int]$c.OwningProcess
        if ($owner -eq $PID) { continue }
        if ($Tree -and $Tree.Contains($owner)) { continue }
        $others += $owner
    }
    return @($others | Sort-Object -Unique)
}

# ---------------------------------------------------------------- 核心

function Start-ProxyCore($Config) {
    $core = Get-Prop $Config 'Core'
    if ($null -eq $core) { return $null }
    $enabled = Get-Prop $core 'Managed'
    if (-not $enabled) { return $null }

    $exe = [string](Get-Prop $core 'Exe')
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { throw ('配置里 Core.Exe 不存在：' + $exe) }
    $argList = @(Get-Prop $core 'Args')
    $logPath = [string](Get-Prop $core 'LogPath')
    $workDir = [string](Get-Prop $core 'WorkDir')
    if (-not $workDir) { $workDir = Split-Path -Parent $exe }

    $outLog = $null
    $errLog = $null
    if ($logPath) {
        $dir = Split-Path -Parent $logPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $outLog = $logPath
        $errLog = [IO.Path]::ChangeExtension($logPath, '.err.log')
    }

    $params = @{
        FilePath         = $exe
        ArgumentList     = ($argList -join ' ')
        WorkingDirectory = $workDir
        WindowStyle      = 'Hidden'
        PassThru         = $true
    }
    if ($outLog) { $params['RedirectStandardOutput'] = $outLog }
    if ($errLog) { $params['RedirectStandardError'] = $errLog }

    $proc = Start-Process @params
    return $proc
}

function Stop-ProxyCore($Core, [int]$ProxyPort) {
    if (-not $Core) { return }
    try { $Core.Refresh() } catch { }
    if ($Core.HasExited) { return }
    $tree = $null
    $others = Test-ProxyInUseByOthers -ProxyPort $ProxyPort -Tree $tree
    if ($others.Count -gt 0) {
        Write-Log ('core: 仍有其他进程在用代理端口（PID ' + ($others -join ',') + '），保留核心不停止')
        return
    }
    try { Stop-Process -Id $Core.Id -Force -ErrorAction SilentlyContinue; Write-Log 'core: 已停止自建核心' } catch { }
}

# ---------------------------------------------------------------- 时区助手

function Start-TimezoneAgent([int]$Port, [string]$Timezone, [string]$Locale, [string]$NavigateUrl, [string]$ReadyFile) {
    if (-not (Test-Path -LiteralPath $script:AgentScript)) { return $null }
    $agentLog = Join-Path $script:LogDir 'tz-agent.log'
    $agentOut = Join-Path $script:LogDir 'tz-agent.out.log'
    $agentErr = Join-Path $script:LogDir 'tz-agent.err.log'
    $args = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', ('"' + $script:AgentScript + '"'),
        '-Port', [string]$Port, '-Timezone', $Timezone, '-Locale', $Locale,
        '-NavigateUrl', ('"' + $NavigateUrl + '"'), '-ReadyFile', ('"' + $ReadyFile + '"'), '-LogPath', ('"' + $agentLog + '"'))
    return (Start-Process -FilePath 'powershell.exe' -ArgumentList $args -WindowStyle Hidden -PassThru -RedirectStandardOutput $agentOut -RedirectStandardError $agentErr)
}

function Stop-TimezoneAgent($Agent) {
    if (-not $Agent) { return }
    try {
        $Agent.Refresh()
        if (-not $Agent.HasExited) { Stop-Process -Id $Agent.Id -Force -ErrorAction SilentlyContinue }
    } catch { }
}

function Initialize-ProfileLocale([string]$ProfileDir, [string]$Locale) {
    if (-not $ProfileDir -or -not $Locale) { return }
    try {
        $defaultDir = Join-Path $ProfileDir 'Default'
        if (-not (Test-Path -LiteralPath $defaultDir)) { New-Item -ItemType Directory -Path $defaultDir -Force | Out-Null }
        $langList = if ($Locale -match '^en') { "$Locale,en" } else { $Locale }
        $utf8NoBom = New-Object Text.UTF8Encoding($false)

        $prefPath = Join-Path $defaultDir 'Preferences'
        $prefs = $null
        $dirty = $false
        if (Test-Path -LiteralPath $prefPath) {
            try { $prefs = Get-Content -LiteralPath $prefPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $prefs = $null }
        }
        if ($null -eq $prefs) {
            $prefs = [pscustomobject]@{}
            $dirty = $true
        }
        if (-not ($prefs.PSObject.Properties['intl'])) {
            $prefs | Add-Member -NotePropertyName 'intl' -NotePropertyValue ([pscustomobject]@{}) -Force
            $dirty = $true
        }
        if ([string]$prefs.intl.accept_languages -ne $langList) {
            $prefs.intl | Add-Member -NotePropertyName 'accept_languages' -NotePropertyValue $langList -Force
            $dirty = $true
        }
        if (-not $prefs.intl.selected_languages -or [string]$prefs.intl.selected_languages -match 'zh') {
            $prefs.intl | Add-Member -NotePropertyName 'selected_languages' -NotePropertyValue $langList -Force
            $dirty = $true
        }
        if (-not ($prefs.PSObject.Properties['countryid_at_install']) -or [int]$prefs.countryid_at_install -eq 17230) {
            # 21843 = 0x5553 ('US'), replacing 17230 = 0x434E ('CN')
            $prefs | Add-Member -NotePropertyName 'countryid_at_install' -NotePropertyValue 21843 -Force
            $dirty = $true
        }
        if ($dirty) {
            [IO.File]::WriteAllText($prefPath, ($prefs | ConvertTo-Json -Depth 16 -Compress), $utf8NoBom)
        }

        $lsPath = Join-Path $ProfileDir 'Local State'
        $ls = $null
        $lsDirty = $false
        if (Test-Path -LiteralPath $lsPath) {
            try { $ls = Get-Content -LiteralPath $lsPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $ls = $null }
        }
        if ($null -eq $ls) {
            $ls = [pscustomobject]@{}
            $lsDirty = $true
        }
        if (-not ($ls.PSObject.Properties['intl'])) {
            $ls | Add-Member -NotePropertyName 'intl' -NotePropertyValue ([pscustomobject]@{}) -Force
            $lsDirty = $true
        }
        if ([string]$ls.intl.app_locale -ne $Locale) {
            $ls.intl | Add-Member -NotePropertyName 'app_locale' -NotePropertyValue $Locale -Force
            $lsDirty = $true
        }
        if ($lsDirty) {
            [IO.File]::WriteAllText($lsPath, ($ls | ConvertTo-Json -Depth 16 -Compress), $utf8NoBom)
        }
    } catch { }
}

# ---------------------------------------------------------------- SSH 隧道

function Start-SshTunnel([string]$Alias, [int]$LocalPort, [string]$RemoteHost, [int]$RemotePort) {
    $sshCmd = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $sshCmd) { $sshCmd = Get-Command ssh -ErrorAction SilentlyContinue }
    if (-not $sshCmd) { throw '找不到 ssh.exe（Windows 自带 OpenSSH 客户端），无法建立隧道。' }

    if (-not (Test-Path -LiteralPath $script:RuntimeDir)) { New-Item -ItemType Directory -Path $script:RuntimeDir -Force | Out-Null }
    $forward = '{0}:{1}:{2}' -f $LocalPort, $RemoteHost, $RemotePort
    $targs = @(
        '-N',
        '-o', 'ExitOnForwardFailure=yes',
        '-o', 'ServerAliveInterval=30',
        '-o', 'ServerAliveCountMax=3',
        '-L', $forward,
        $Alias
    )
    $proc = Start-Process -FilePath $sshCmd.Source -ArgumentList $targs -WindowStyle Hidden -PassThru
    Set-Content -LiteralPath (Join-Path $script:RuntimeDir 'tunnel.pid') -Value $proc.Id -Encoding ASCII

    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 250
        $proc.Refresh()
        if ($proc.HasExited) { throw ('SSH 隧道启动失败（ssh 退出码 ' + $proc.ExitCode + '）：' + $Alias) }
        if (Test-PortOpen $LocalPort) { return $proc }
    }
    throw ('SSH 隧道没有在 15 秒内监听 127.0.0.1:{0}' -f $LocalPort)
}

# ---------------------------------------------------------------- 快捷方式

function Install-Shortcut($Browser) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $vbs = Join-Path $script:Root 'Start-ClaudeBrowser.vbs'
    if (-not (Test-Path -LiteralPath $vbs)) { throw ('缺少 vbs：' + $vbs) }
    $path = Join-Path $desktop '专用浏览器.lnk'
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($path)
    $lnk.TargetPath = (Join-Path $env:SystemRoot 'System32\wscript.exe')
    $lnk.Arguments = '"' + $vbs + '"'
    $lnk.WorkingDirectory = $script:Root
    $lnk.IconLocation = [string]$Browser.Path
    $lnk.Description = '独立 profile 的专用浏览器（强制代理，泄漏即断）'
    $lnk.Save()
    Write-Host ('已创建桌面快捷方式：' + $path) -ForegroundColor Green
    return $path
}

# ================================================================ 主流程

$mutex = $null
$locked = $false
$core = $null
$startedCore = $false
$corePid = 0
$agent = $null
$tzReadyFile = ''
$sessionWritten = $false
$browser = $null
$tunnelProc = $null
$tunnelOwned = $false

if ($InstallShortcut) {
    try {
        $b = Get-Browser -Preferred $UseBrowser
        [void](Install-Shortcut $b)
        exit 0
    } catch {
        Write-Host ('创建快捷方式失败：' + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
}

try {
    if (Test-IsAdministrator) { throw '请用普通用户启动，不要以管理员身份运行浏览器。' }

    $config      = Read-LauncherConfig
    $proxyUrl    = [string]$config.ProxyUrl
    $expectExit  = [string]$config.ExpectExitIP
    $probeUrl    = [string]$config.ProbeUrl
    $extraProbe  = [string](Get-Prop $config 'ExtraProbeUrl')
    if ($extraProbe -and $extraProbe -notmatch '^https?://') { throw ("ExtraProbeUrl 必须是 http/https 地址：{0}" -f $extraProbe) }
    $targetUrl   = [string]$config.TargetUrl
    $proxyPort   = [int]([regex]::Match($proxyUrl, ':(\d{1,5})/?$')).Groups[1].Value
    $timezoneCfg = Get-Prop $config 'Timezone'
    $tzEnabled   = $false
    $tzId        = ''
    $tzLocale    = 'en-US'
    if ($timezoneCfg) {
        $enabled = Get-Prop $timezoneCfg 'Enabled'
        if ($enabled) {
            $tzEnabled = $true
            $tzId = [string](Get-Prop $timezoneCfg 'Id')
            $localeRaw = [string](Get-Prop $timezoneCfg 'Locale')
            if ($localeRaw) { $tzLocale = ($localeRaw -split ',')[0].Trim() }
            if (-not $tzId) { throw 'Timezone.Enabled 为 true，但 Timezone.Id 为空。' }
        }
    }

    $preferred = $UseBrowser
    $browserCfg = Get-Prop $config 'Browser'
    if ($preferred -eq 'auto' -and $browserCfg) {
        $cfgPreferred = [string](Get-Prop $browserCfg 'Preferred')
        if ($cfgPreferred -and $cfgPreferred -ne 'auto') { $preferred = $cfgPreferred }
    }
    if ($preferred -notin @('auto', 'ego', 'chrome', 'edge', 'brave')) { throw ("Browser.Preferred 非法：{0}" -f $preferred) }

    $browser = Get-Browser -Preferred $preferred
    $profile = $browser.Profile

    # ---------- SSH 隧道（可选）----------
    $tunnelCfg = Get-Prop $config 'Tunnel'
    if ($tunnelCfg -and (Get-Prop $tunnelCfg 'Enabled')) {
        $tAlias = [string](Get-Prop $tunnelCfg 'SshHostAlias')
        $tLocal = [int](Get-Prop $tunnelCfg 'LocalPort')
        $tRemoteHost = [string](Get-Prop $tunnelCfg 'RemoteHost')
        $tRemotePort = [int](Get-Prop $tunnelCfg 'RemotePort')
        if (-not $tAlias) { throw 'Tunnel.Enabled 为 true，但 Tunnel.SshHostAlias 为空。' }
        if (-not $tRemoteHost) { $tRemoteHost = '127.0.0.1' }
        if ($tLocal -ne $proxyPort) {
            throw ("Tunnel.LocalPort({0}) 必须和 ProxyUrl 里的端口({1})一致。" -f $tLocal, $proxyPort)
        }
        if (Test-PortOpen $proxyPort) {
            Write-Log ('tunnel: 复用已存在的 127.0.0.1:' + $proxyPort)
        } else {
            $tunnelProc = Start-SshTunnel -Alias $tAlias -LocalPort $tLocal -RemoteHost $tRemoteHost -RemotePort $tRemotePort
            $tunnelOwned = $true
            Write-Log ('tunnel: 已建立 {0}:{1}:{2} -> {3}，pid={4}' -f $tLocal, $tRemoteHost, $tRemotePort, $tAlias, $tunnelProc.Id)
        }
    }

    # ---------- 代理端口 / 核心 ----------
    $coreCfg = Get-Prop $config 'Core'
    $coreManaged = $false
    if ($coreCfg) {
        if (Get-Prop $coreCfg 'Managed') { $coreManaged = $true }
    }

    if (-not (Test-PortOpen $proxyPort)) {
        if (-not $coreManaged) {
            throw ("代理端口 {0} 没在监听（{1}），且配置里没有启用可托管的 Core。" -f $proxyPort, (Sanitize-Text $proxyUrl))
        }
        $core = Start-ProxyCore $config
        if (-not $core) { throw '自建核心没有启动起来。' }
        $startedCore = $true
        $corePid = $core.Id
        $ready = $false
        for ($i = 0; $i -lt 40; $i++) {
            $core.Refresh()
            if ($core.HasExited) { throw '自建核心启动后立刻退出了。' }
            if (Test-PortOpen $proxyPort) { $ready = $true; break }
            Start-Sleep -Milliseconds 250
        }
        if (-not $ready) { throw ("自建核心没有打开端口 {0}。" -f $proxyPort) }
        Write-Log ('core: 已拉起自建核心 pid=' + $corePid)
    } elseif ($coreManaged) {
        # 端口已经开着：托管模式下必须确认占用者就是配置里的核心，否则拒绝复用
        $listen0 = $null
        try { $listen0 = Get-NetTCPConnection -State Listen -LocalPort $proxyPort -ErrorAction Stop | Select-Object -First 1 } catch { }
        if ($listen0) {
            $owner0 = [int]$listen0.OwningProcess
            $ownerPath = ''
            try { $p0 = Get-Process -Id $owner0 -ErrorAction Stop; if ($p0) { $ownerPath = [string]$p0.Path } } catch { }
            $wantExe = [string](Get-Prop $coreCfg 'Exe')
            if ($wantExe -and $ownerPath -and ($ownerPath -ne $wantExe)) {
                throw ("代理端口 {0} 被 {1} 占用（PID {2}），不是配置的核心，拒绝复用。" -f $proxyPort, $ownerPath, $owner0)
            }
        }
    }

    $ownerPid = 0
    $ownerName = ''
    try {
        $listenInfo = Get-NetTCPConnection -State Listen -LocalPort $proxyPort -ErrorAction Stop | Select-Object -First 1
        if ($listenInfo) {
            $ownerPid = [int]$listenInfo.OwningProcess
            $op = Get-Process -Id $ownerPid -ErrorAction SilentlyContinue
            if ($op) { $ownerName = [string]$op.ProcessName }
        }
    } catch { }
    Write-Log ('preflight: 端口 {0} 监听 PID={1} ({2})' -f $proxyPort, $ownerPid, $ownerName)

    # ---------- 预检：出口 IP ----------
    $exitIp = $null
    $lastError = ''
    $retries = [int](Get-ConfigValue $config 'ProbeRetries' 5)
    if ($retries -lt 1) { $retries = 1 }
    for ($i = 0; $i -lt $retries; $i++) {
        try {
            $exitIp = Get-ExitIp -ProxyUrl $proxyUrl -ProbeUrl $probeUrl
            $lastError = ''
        } catch {
            $lastError = $_.Exception.Message
            $exitIp = $null
        }
        if ($exitIp -eq $expectExit) { break }
        if ($exitIp) {
            $lastError = ('出口 IP 不对：实测 {0}，期望 {1}（探针 {2}）' -f $exitIp, $expectExit, $probeUrl)
            Write-Log ('preflight: ' + $lastError)
        }
        if ($i -lt $retries - 1) { Start-Sleep -Seconds 2 }
    }
    if ($exitIp -ne $expectExit) {
        throw ("出口校验失败（{0} 次）：{1}" -f $retries, $lastError)
    }

    # 额外探针：证明"非 Claude 域名"也从同一个住宅出口出去（单出口不变量）
    if ($extraProbe) {
        $extraIp = $null
        $extraErr = ''
        for ($i = 0; $i -lt $retries; $i++) {
            try { $extraIp = Get-ExitIp -ProxyUrl $proxyUrl -ProbeUrl $extraProbe; $extraErr = '' } catch { $extraErr = $_.Exception.Message; $extraIp = $null }
            if ($extraIp -eq $expectExit) { break }
            if ($extraIp) {
                $extraErr = ('额外探针出口不对：实测 {0}，期望 {1}（{2}）' -f $extraIp, $expectExit, $extraProbe)
                Write-Log ('preflight extra: ' + $extraErr)
            }
            if ($i -lt $retries - 1) { Start-Sleep -Seconds 2 }
        }
        if ($extraIp -ne $expectExit) {
            throw ("额外探针校验失败：{0}（{1}）" -f $extraProbe, $extraErr)
        }
    }

    if ($CheckOnly -or $DeepCheck) {
        # ---------- 风控体检：Profile 语言/地区/同步 + 时区助手日志 ----------
        $riskNotes = New-Object System.Collections.Generic.List[string]
        $prefFile = Join-Path (Join-Path $profile 'Default') 'Preferences'
        if (Test-Path -LiteralPath $prefFile) {
            try {
                $pf = Get-Content -LiteralPath $prefFile -Raw -Encoding UTF8 | ConvertFrom-Json
                $pfIntl   = Get-Prop $pf 'intl'
                $pfSync   = Get-Prop $pf 'sync'
                $pfGoogle = Get-Prop $pf 'google'
                $pfGsvc   = Get-Prop $pfGoogle 'services'
                $accLang  = if ($pfIntl) { [string](Get-Prop $pfIntl 'accept_languages') } else { '' }
                $selLang  = if ($pfIntl) { [string](Get-Prop $pfIntl 'selected_languages') } else { '' }
                $cidVal   = Get-Prop $pf 'countryid_at_install'
                $cid      = if ($null -ne $cidVal) { [int]$cidVal } else { 0 }
                $syncOn   = [bool](Get-Prop $pfSync 'has_setup_completed') -or [bool](Get-Prop $pfGsvc 'account_id')
                if ($accLang -match 'zh' -or $selLang -match 'zh') { $riskNotes.Add("WARN:Profile语言含zh($accLang/$selLang)") }
                if ($cid -eq 17230) { $riskNotes.Add('WARN:countryid_at_install=CN(17230)') }
                if ($syncOn) { $riskNotes.Add('WARN:检测到浏览器账号同步已开启') }
                if ($riskNotes.Count -eq 0) { $riskNotes.Add("Profile=干净(lang=$accLang,cid=$cid,sync=off)") }
            } catch {
                $riskNotes.Add('WARN:Preferences读取失败')
            }
        } else {
            $riskNotes.Add('Profile=未初始化(首次启动自动写入en-US)')
        }

        $tzLogPath = Join-Path $script:LogDir 'tz-agent.log'
        $tzErrPath = Join-Path $script:LogDir 'tz-agent.err.log'
        $tzErrHits = 0
        if (Test-Path -LiteralPath $tzLogPath) {
            $tail = @(Get-Content -LiteralPath $tzLogPath -Tail 50 -ErrorAction SilentlyContinue)
            $tzErrHits = @($tail | Where-Object { $_ -match '\bERR\b' }).Count
        }
        $tzStderrLen = if (Test-Path -LiteralPath $tzErrPath) { (Get-Item -LiteralPath $tzErrPath).Length } else { 0 }
        if ($tzErrHits -gt 0 -or $tzStderrLen -gt 0) {
            $riskNotes.Add("WARN:tz-agent有报错(logErr=$tzErrHits,stderr=${tzStderrLen}B)")
        } else {
            $riskNotes.Add('tz-agent日志=正常')
        }

        if ($DeepCheck) {
            Write-Output '--- DeepCheck（风控深度情报）---'
            try {
                $ipApiRaw = Invoke-ProxyHttpGet -ProxyUrl $proxyUrl -Url ("http://ip-api.com/json/{0}?fields=status,countryCode,regionName,city,timezone,isp,org,as,reverse,proxy,hosting" -f $exitIp) -TimeoutMs 10000
                $ipApi = $ipApiRaw | ConvertFrom-Json
                if ($ipApi -and $ipApi.status -eq 'success') {
                    Write-Output ("  ip-api      : {0}/{1}/{2} | tz={3} | {4} | hosting={5} proxy={6} rDNS='{7}'" -f $ipApi.countryCode, $ipApi.regionName, $ipApi.city, $ipApi.timezone, $ipApi.as, $ipApi.hosting, $ipApi.proxy, $ipApi.reverse)
                }
            } catch { Write-Output ('  ip-api      : 查询失败 - ' + $_.Exception.Message) }

            try {
                $mmRaw = Invoke-ProxyHttpGet -ProxyUrl $proxyUrl -Url ("https://ip.guide/{0}" -f $exitIp) -TimeoutMs 10000
                $mm = $mmRaw | ConvertFrom-Json
                if ($mm -and $mm.location) {
                    $mmCity = if ($mm.location.city) { [string]$mm.location.city } else { 'null' }
                    $mmTz   = [string]$mm.location.timezone
                    $tzDiff = if ($tzEnabled -and $mmTz -and ($mmTz -ne $tzId)) { " [注意: 与配置时区 $tzId 不一致]" } else { '' }
                    Write-Output ("  MaxMind库   : {0}/{1} | tz={2}{3}" -f $mm.location.country, $mmCity, $mmTz, $tzDiff)
                }
            } catch { Write-Output ('  MaxMind库   : 查询失败 - ' + $_.Exception.Message) }

            try {
                $scamHtml = Invoke-ProxyHttpGet -ProxyUrl $proxyUrl -Url ("https://scamalytics.com/ip/{0}" -f $exitIp) -TimeoutMs 12000
                $scScore = if ($scamHtml -match '"score"\s*:\s*"?(\d+)"?') { $Matches[1] } else { '?' }
                $scRisk  = if ($scamHtml -match '"risk"\s*:\s*"([^"]+)"') { $Matches[1] } else { '?' }
                $scSrv   = if ($scamHtml -match 'Server</th>\s*<td[^>]*>\s*(?:<[^>]+>\s*)*(Yes|No)') { $Matches[1] } else { '?' }
                $scVpn   = if ($scamHtml -match 'Anonymizing VPN</th>\s*<td[^>]*>\s*(?:<[^>]+>\s*)*(Yes|No)') { $Matches[1] } else { '?' }
                $scRes   = if ($scamHtml -match 'Residential Proxy</th>\s*<td[^>]*>\s*(?:<[^>]+>\s*)*(Yes|No)') { $Matches[1] } else { '?' }
                Write-Output ("  Scamalytics : score={0} ({1}) | Server={2} | VPN={3} | ResProxy={4}" -f $scScore, $scRisk, $scSrv, $scVpn, $scRes)
            } catch { Write-Output ('  Scamalytics : 查询失败 - ' + $_.Exception.Message) }
        }

        Write-Output ('CHECK_OK: 出口 IP={0}；浏览器={1} {2}；代理={3}；探针={4}；时区={5}；体检=[{6}]' -f `
                $exitIp, $browser.Name, $browser.Version, (Sanitize-Text $proxyUrl), $probeUrl, $(if ($tzEnabled) { $tzId } else { '不启用' }), ($riskNotes -join '; '))
        exit 0
    }

    # ---------- 单实例 ----------
    $mutex = New-Object Threading.Mutex($false, $script:MutexName)
    $locked = $mutex.WaitOne(0)
    if (-not $locked) {
        # 已有会话：把 URL 转交给它，不要开第二个看门狗
        $sess = $null
        if (Test-Path -LiteralPath $script:SessionPath) {
            try { $sess = Get-Content -LiteralPath $script:SessionPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
        }
        $alive = $false
        if ($sess) {
            $sp = Get-Process -Id ([int](Get-Prop $sess 'pid')) -ErrorAction SilentlyContinue
            if ($sp) { $alive = $true }
        }
        if (-not $alive) { throw '检测到另一个启动器实例在运行，但找不到它的浏览器进程，已退出。' }

        $forwardUrl = $targetUrl
        if ($Url -and @($Url).Count -gt 0 -and $Url[0]) { $forwardUrl = [string]$Url[0] }
        # 转交路径也带全硬化参数：万一原实例刚好死了、由它接管，不能出现"半套硬化"的窗口
        $fwd = New-Object System.Collections.Generic.List[string]
        $fwd.Add('--user-data-dir="' + $profile + '"')
        if (-not $TestBypass) {
            $fwd.Add('--proxy-server="' + $proxyUrl + '"')
            $fwd.Add('--proxy-bypass-list="<-loopback>"')
            $fwd.Add('--host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1"')
            $fwd.Add('--disable-quic')
            $fwd.Add('--force-webrtc-ip-handling-policy=disable_non_proxied_udp')
        }
        $fwd.Add('--disable-extensions')
        $fwd.Add('--no-first-run')
        if ($tzEnabled) {
            $fwd.Add('--accept-lang=' + $tzLocale)
            $fwd.Add('--lang=' + $tzLocale)
        }
        $fwd.Add('--new-window')
        $fwd.Add('"' + $forwardUrl + '"')
        Start-Process -FilePath $browser.Path -ArgumentList ($fwd -join ' ') | Out-Null
        Write-Log ('single-instance: 转交 URL ' + $forwardUrl)
        exit 0
    }

    if (Test-Path -LiteralPath $script:SessionPath) {
        Remove-Item -LiteralPath $script:SessionPath -Force -ErrorAction SilentlyContinue
    }

    # 互斥体到手，说明没有存活会话：清掉残留的旧浏览器进程
    $stale = Stop-ProfileProcesses $profile
    if ($stale -gt 0) {
        Write-Log ('start: 清理残留浏览器进程 ' + $stale + ' 个')
        Start-Sleep -Milliseconds 600
    }

    if ($ResetProfile -and (Test-Path -LiteralPath $profile)) {
        Remove-Item -LiteralPath $profile -Recurse -Force -ErrorAction SilentlyContinue
        Write-Log 'start: profile 已重置'
    }
    if (-not (Test-Path -LiteralPath $profile)) { New-Item -ItemType Directory -Path $profile -Force | Out-Null }
    if ($tzEnabled) { Initialize-ProfileLocale -ProfileDir $profile -Locale $tzLocale }

    # ---------- 启动浏览器 ----------
    $launchUrl = $targetUrl
    if ($Url -and @($Url).Count -gt 0 -and $Url[0]) { $launchUrl = [string]$Url[0] }

    # 时区/语言开启时，浏览器先落在 about:blank；助手接管覆盖后再导航到目标页，
    # 保证首屏（含 Cloudflare 这类页面脚本）读到的是覆盖后的值。
    $startUrl = $launchUrl
    if ($tzEnabled) {
        $startUrl = 'about:blank'
        $tzReadyFile = Join-Path $script:RuntimeDir 'tz-ready'
        Remove-Item -LiteralPath $tzReadyFile -Force -ErrorAction SilentlyContinue
    }

    $flags = New-Object System.Collections.Generic.List[string]
    $flags.Add('--user-data-dir="' + $profile + '"')
    if (-not $TestBypass) {
        $flags.Add('--proxy-server="' + $proxyUrl + '"')
        $flags.Add('--proxy-bypass-list="<-loopback>"')
        $flags.Add('--host-resolver-rules="MAP * ~NOTFOUND , EXCLUDE 127.0.0.1"')
        $flags.Add('--disable-quic')
        $flags.Add('--force-webrtc-ip-handling-policy=disable_non_proxied_udp')
    } else {
        Write-Log 'start: TESTBYPASS —— 故意不挂代理，用于验证看门狗'
    }
    $flags.Add('--disable-extensions')
    $flags.Add('--disable-background-networking')
    $flags.Add('--disable-background-mode')
    $flags.Add('--no-first-run')
    $flags.Add('--no-default-browser-check')
    if ($tzEnabled) {
        $flags.Add('--accept-lang=' + $tzLocale)
        $flags.Add('--lang=' + $tzLocale)
    }

    $cdpPort = 0
    if ($tzEnabled) {
        $cdpPort = Get-FreeTcpPort
        $flags.Add('--remote-debugging-port=' + $cdpPort)
    }

    $flags.Add('--new-window')
    $flags.Add('"' + $startUrl + '"')

    Start-Process -FilePath $browser.Path -ArgumentList ($flags -join ' ') | Out-Null

    if ($tzEnabled) {
        $agent = Start-TimezoneAgent -Port $cdpPort -Timezone $tzId -Locale $tzLocale -NavigateUrl $launchUrl -ReadyFile $tzReadyFile
        if ($agent) { Write-Log ('tz: 助手已启动 pid=' + $agent.Id + ' tz=' + $tzId + ' cdp=' + $cdpPort) }
        else { throw '时区/语言助手没有启动，已按 fail-closed 关闭。' }

        # 助手接管失败（未写 ready）就不放行，避免出现"没有覆盖"的页面
        # 给冷启动（新 Profile 初始化 + C# 首次编译）留足 25 秒缓冲，平时热启动 <1 秒即完成
        $ready = $false
        for ($i = 0; $i -lt 250; $i++) {
            if (Test-Path -LiteralPath $tzReadyFile) { $ready = $true; break }
            $agent.Refresh()
            if ($agent.HasExited) { break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $ready) {
            throw ('时区/语言助手没有在 25 秒内接管浏览器（导航未完成），已按 fail-closed 关闭：' + $launchUrl + '（详见 logs\tz-agent.log）')
        }
        Write-Log 'tz: 首屏已覆盖并导航'
    }

    # 等主进程出现（优先取有可见窗口的那个；有的浏览器会先起一个引导进程）
    $rootPid = 0
    $fallbackPid = 0
    for ($i = 0; $i -lt 80; $i++) {
        $snap = Get-ProcessSnapshot $profile
        $mains = @($snap.Mains)
        if ($mains.Count -gt 0) {
            if (-not $fallbackPid) { $fallbackPid = [int]$mains[0].ProcessId }
            foreach ($m in $mains) {
                $mp = Get-Process -Id ([int]$m.ProcessId) -ErrorAction SilentlyContinue
                if ($mp -and $mp.MainWindowHandle -ne 0) { $rootPid = [int]$m.ProcessId; break }
            }
            if ($rootPid) { break }
            if ($i -ge 12) { $rootPid = $fallbackPid; break }
        }
        Start-Sleep -Milliseconds 250
    }
    if (-not $rootPid) { $rootPid = $fallbackPid }
    if (-not $rootPid) { throw '浏览器没有在限定时间内启动。' }

    if (-not (Test-Path -LiteralPath $script:RuntimeDir)) { New-Item -ItemType Directory -Path $script:RuntimeDir -Force | Out-Null }
    $session = [pscustomobject]@{
        pid         = $rootPid
        browser     = $browser.Name
        profile     = $profile
        startedCore = $startedCore
        corePid     = $corePid
        startedAt   = (Get-Date).ToString('s')
        url         = $launchUrl
    }
    $session | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:SessionPath -Encoding UTF8
    $sessionWritten = $true
    Write-Log ('start: 浏览器 pid=' + $rootPid + ' (' + $browser.Name + ')，看门狗启动')

    # ---------- 看门狗 ----------
    $nextHealth = (Get-Date).AddSeconds(20)
    $healthFailures = 0
    $extraFailures = 0
    $graceUntil = (Get-Date).AddSeconds(3)
    $leak = $null
    $sawWindow = $false
    $windowGoneAt = $null

    while ($true) {
        $snap = Get-ProcessSnapshot $profile
        if (@($snap.Mains).Count -eq 0) {
            Write-Log 'watch: 浏览器已关闭'
            break
        }

        # 浏览器自我重启时主进程会换人，会话文件跟着更新
        if (-not $snap.Members.Contains($rootPid)) {
            $newMain = @($snap.Mains) | Select-Object -First 1
            if ($newMain) {
                $rootPid = [int]$newMain.ProcessId
                $session.pid = $rootPid
                $session | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:SessionPath -Encoding UTF8
                Write-Log ('watch: 主进程变更，新 pid=' + $rootPid)
            }
        }

        # 有的浏览器关窗后进程还在后台活着：靠窗口消失判断"用户已经关掉"
        $hasWindow = $false
        foreach ($id in @($snap.Members)) {
            $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
            if ($proc -and $proc.MainWindowHandle -ne 0) { $hasWindow = $true; break }
        }
        if ($hasWindow) {
            $sawWindow = $true
            $windowGoneAt = $null
        } elseif ($sawWindow) {
            if (-not $windowGoneAt) {
                $windowGoneAt = Get-Date
            } elseif (((Get-Date) - $windowGoneAt).TotalSeconds -ge 8) {
                Write-Log 'watch: 窗口已关闭（进程仍在后台），按关闭处理'
                [void](Stop-ProfileProcesses $profile)
                break
            }
        }

        # 时区/语言助手是覆盖的唯一来源：它死了，页面就退回系统时区，按泄漏处理
        if ($agent -and $hasWindow -and (Get-Date) -gt $graceUntil) {
            try {
                $agent.Refresh()
                if ($agent.HasExited) { $leak = '时区/语言助手已退出，页面覆盖失效'; break }
            } catch { }
        }

        if ($startedCore -and $core) {
            $core.Refresh()
            if ($core.HasExited) { $leak = '自建核心已退出，浏览器将关闭'; break }
        }
        if (-not (Test-PortOpen $proxyPort)) { $leak = ('代理端口 {0} 已消失' -f $proxyPort); break }

        $members = $snap.Members
        foreach ($c in @(Get-NetTCPConnection -ErrorAction SilentlyContinue)) {
            if ($c.State -in @('Listen', 'Bound', 'Closed', 'DeleteTCB')) { continue }
            if ([int]$c.RemotePort -eq 0) { continue }
            if (-not $members.Contains([int]$c.OwningProcess)) { continue }
            if (Test-IsLoopbackAddress ([string]$c.RemoteAddress)) { continue }
            $proc = $null
            try { $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$c.OwningProcess) -ErrorAction Stop } catch { }
            $pname = ''
            $pcmd = ''
            if ($proc) {
                $pname = [string]$proc.Name
                $pcmd = [string]$proc.CommandLine
                if ($pcmd.Length -gt 300) { $pcmd = $pcmd.Substring(0, 300) + '...' }
            }
            $leak = ('检测到非代理流量：PID {0} ({1}) -> {2}:{3}；命令行：{4}' -f $c.OwningProcess, $pname, $c.RemoteAddress, $c.RemotePort, $pcmd)
            break
        }
        if ($leak) { break }

        if ((Get-Date) -ge $nextHealth) {
            $healthOk = $true
            try {
                $ip = Get-ExitIp -ProxyUrl $proxyUrl -ProbeUrl $probeUrl
                if ($ip -ne $expectExit) {
                    $leak = ('出口 IP 变成 {0}，期望 {1}' -f $ip, $expectExit)
                    break
                }
            } catch {
                $healthOk = $false
                $healthFailures++
                Write-Log ('health: 第 {0}/3 次失败：{1}' -f $healthFailures, $_.Exception.Message)
                if ($healthFailures -ge 3) { $leak = ('出口连续 3 次不可用：' + $_.Exception.Message); break }
            }
            if ($extraProbe) {
                try {
                    $ip2 = Get-ExitIp -ProxyUrl $proxyUrl -ProbeUrl $extraProbe
                    if ($ip2 -ne $expectExit) {
                        $leak = ('额外探针出口变成 {0}，期望 {1}（{2}）' -f $ip2, $expectExit, $extraProbe)
                        break
                    }
                } catch {
                    $healthOk = $false
                    $extraFailures++
                    Write-Log ('health extra: 第 {0}/3 次失败：{1}' -f $extraFailures, $_.Exception.Message)
                    if ($extraFailures -ge 3) { $leak = ('额外探针连续 3 次不可用：' + $_.Exception.Message); break }
                }
            }
            if ($healthOk) {
                if ($healthFailures -gt 0 -or $extraFailures -gt 0) { Write-Log 'health: 已恢复' }
                $healthFailures = 0
                $extraFailures = 0
            }
            $nextHealth = (Get-Date).AddSeconds(20)
        }

        if ((Get-Date) -lt $graceUntil) { Start-Sleep -Milliseconds 700 } else { Start-Sleep -Seconds 2 }
    }

    if ($leak) {
        Write-Log ('STOP: ' + $leak)
        # 顺序固定：先断网（停核心），再关浏览器
        if ($startedCore) { Stop-ProxyCore -Core $core -ProxyPort $proxyPort }
        [void](Stop-ProfileProcesses $profile)
        Show-Message ("检测到浏览器有流量没走代理，保护已触发：`n`n配置的代理已切断（如自建则停核心），浏览器已关闭。`n`n原因：" + $leak)
        exit 1
    }

    Write-Log 'watch: 正常结束'
    exit 0
} catch {
    $reason = $_.Exception.Message
    Write-Log ('FAIL: ' + $reason)

    if ($startedCore) { try { Stop-ProxyCore -Core $core -ProxyPort $proxyPort } catch { } }
    if (-not ($CheckOnly -or $DeepCheck)) {
        try { if ($browser) { [void](Stop-ProfileProcesses $browser.Profile) } } catch { }
    }
    Stop-TimezoneAgent $agent

    if ($CheckOnly -or $DeepCheck) {
        Write-Host ('CHECK_FAILED: ' + $reason) -ForegroundColor Red
    } else {
        Show-Message ("专用浏览器没能启动：`n`n" + $reason + "`n`n（已按 fail-closed 处理：不启动浏览器）")
    }
    exit 1
} finally {
    Stop-TimezoneAgent $agent
    if ($startedCore) { try { Stop-ProxyCore -Core $core -ProxyPort $proxyPort } catch { } }
    if ($tunnelOwned -and $tunnelProc) {
        try {
            $tunnelProc.Refresh()
            if (-not $tunnelProc.HasExited) {
                Stop-Process -Id $tunnelProc.Id -Force -ErrorAction SilentlyContinue
                Write-Log 'tunnel: 已关闭本次建立的隧道'
            }
        } catch { }
    }
    if ($tzReadyFile) {
        try { Remove-Item -LiteralPath $tzReadyFile -Force -ErrorAction SilentlyContinue } catch { }
    }
    if ($sessionWritten) {
        try { Remove-Item -LiteralPath $script:SessionPath -Force -ErrorAction SilentlyContinue } catch { }
    }
    if ($locked -and $mutex) { try { $mutex.ReleaseMutex() } catch { } }
    if ($mutex) { $mutex.Dispose() }
}
