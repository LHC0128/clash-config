#Requires -Version 5.1
<#
.SYNOPSIS
  新电脑一键安装：Clash Verge 配置 + 路由（默认分流，可选服务器端全量住宅）+ kill-switch + DNS 防泄漏 + 计划任务。
.DESCRIPTION
  前提：Windows 10/11 x64、管理员 PowerShell、已安装 Clash Verge Rev 2.5.10（或 >=2.5）。
  本脚本只改本机 Verge 配置和 Windows 策略，不动 VPS。
  专用浏览器与 SSH 隧道是独立的下一步：install-browser.ps1 / setup-ssh-tunnel.ps1。
.EXAMPLE
  Set-ExecutionPolicy Bypass -Scope Process -Force
  .\install-client.ps1
#>
[CmdletBinding()]
param(
    [string]$VergeExe = '',
    [switch]$SkipFirstRun,
    [string]$SourceDir = ''
)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$Data = if ($SourceDir) { (Resolve-Path -LiteralPath $SourceDir).Path } else { Join-Path $Root 'files' }
$VergeDir = Join-Path $env:APPDATA 'io.github.clash-verge-rev.clash-verge-rev'
$Tools = 'C:\ProgramData\ClashTools'
$PS = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$CRLF = [string][char]13 + [string][char]10
$pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')

function Log($m) { Write-Host ('[install] ' + $m) }
function Save-Text($Path, $Text) { [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }
function Find-VergeExe {
    $candidates = @()
    if ($VergeExe) { $candidates += $VergeExe }
    $candidates += 'C:\Program Files\Clash Verge\clash-verge.exe'
    if ($pf86) { $candidates += (Join-Path $pf86 'Clash Verge\clash-verge.exe') }
    $candidates += @(
        (Join-Path $env:LOCALAPPDATA 'Programs\Clash Verge\clash-verge.exe'),
        (Join-Path $env:LOCALAPPDATA 'Clash Verge\clash-verge.exe')
    )
    foreach ($p in $candidates) { if ($p -and (Test-Path -LiteralPath $p)) { return $p } }
    return $null
}
function Set-YamlKey([string]$Text, [string]$Key, [string]$Value) {
    $line = $Key + ': ' + $Value
    if ($Text -match ('(?m)^' + [regex]::Escape($Key) + ':.*$')) {
        return [regex]::Replace($Text, ('(?m)^' + [regex]::Escape($Key) + ':.*$'), $line)
    }
    return $Text.TrimEnd() + $CRLF + $line + $CRLF
}
function Wait-VergeYaml([int]$Seconds) {
    $p = Join-Path $VergeDir 'verge.yaml'
    for ($i = 0; $i -lt $Seconds; $i++) {
        if (Test-Path -LiteralPath $p) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw '请以管理员身份运行 PowerShell（右键 → 以管理员身份运行）。' }

$Exe = Find-VergeExe
if (-not $Exe) { throw '未找到 Clash Verge（clash-verge.exe）。请先安装 Clash Verge Rev 2.5.10 或更新版本。' }
Log ('Clash Verge：' + $Exe)

Log '停止 Clash Verge'
Get-Process clash-verge -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 3

# ---- 0) 备份 ---------------------------------------------------------------
if (Test-Path $VergeDir) {
    $bk = Join-Path ([Environment]::GetFolderPath('Desktop')) ('clash-verge-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip')
    try { Compress-Archive -Path (Join-Path $VergeDir '*') -DestinationPath $bk -Force; Log ('已备份旧配置 -> ' + $bk) }
    catch { Log ('备份跳过: ' + $_.Exception.Message) }
}

# ---- 1) profile / 全局脚本 / DNS 模板 -------------------------------------
New-Item -ItemType Directory -Force -Path $VergeDir | Out-Null
New-Item -ItemType Directory -Force -Path (Join-Path $VergeDir 'profiles') | Out-Null
Copy-Item (Join-Path $Data 'profiles.yaml') $VergeDir -Force
Copy-Item (Join-Path $Data 'profiles\*') (Join-Path $VergeDir 'profiles') -Force
Copy-Item (Join-Path $Data 'dns_config.yaml') $VergeDir -Force
Log '已写入 profile / 全局扩展脚本 / DNS 模板'

# ---- 2) 首次启动生成 verge.yaml ------------------------------------------
if (-not $SkipFirstRun -and -not (Test-Path (Join-Path $VergeDir 'verge.yaml'))) {
    Log '首次启动 Verge 生成基础配置（最多等 60 秒）...'
    Start-Process $Exe
    if (-not (Wait-VergeYaml 60)) { Log '警告：60 秒内没等到 verge.yaml，仍继续写配置' }
    Get-Process clash-verge -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
}

$vergeYaml = Join-Path $VergeDir 'verge.yaml'
if (Test-Path $vergeYaml) {
    $vy = Get-Content $vergeYaml -Raw
    $pairs = [ordered]@{
        'enable_tun_mode'            = 'true'
        'enable_system_proxy'        = 'false'
        'enable_auto_launch'         = 'true'
        'enable_dns_settings'        = 'false'
        'enable_builtin_enhanced'    = 'true'
        'enable_external_controller' = 'true'
    }
    foreach ($k in $pairs.Keys) { $vy = Set-YamlKey $vy $k $pairs[$k] }
    Save-Text $vergeYaml $vy
    Log '已设置：TUN 开 / 系统代理关 / 开机自启 / 外部控制器 / 内置 DNS'
} else {
    Log '警告：verge.yaml 不存在，跳过设置（打开 Verge 后再跑一次本脚本）'
}

# ---- 3) 修正 Verge 生成的 config.yaml -------------------------------------
if (-not $SkipFirstRun) {
    Start-Process $Exe
    Start-Sleep -Seconds 20
    Get-Process clash-verge -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
}
$cfg = Join-Path $VergeDir 'config.yaml'
if (Test-Path $cfg) {
    $c = Get-Content $cfg -Raw
    if ($c -match '(?m)^ipv6:') { $c = [regex]::Replace($c, '(?m)^ipv6:.*$', 'ipv6: false') }
    else { $c = $c.TrimEnd() + $CRLF + 'ipv6: false' + $CRLF }
    if ($c -match '(?m)^(\s+)stack:\s*\S+$') {
        $replacement = '$' + '{1}stack: mixed'
        $c = [regex]::Replace($c, '(?m)^(\s+)stack:\s*\S+$', $replacement)
    }
    Save-Text $cfg $c
    Log '已修正 config.yaml：ipv6=false、tun.stack=mixed'
} else {
    Log '警告：config.yaml 不存在，打开 Verge 后再跑一次本脚本'
}

# ---- 4) Windows 策略：Edge / DNS 客户端 -----------------------------------
$edge = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
New-Item -Path $edge -Force | Out-Null
New-ItemProperty -Path $edge -Name 'DnsOverHttpsMode' -Value 'off' -PropertyType String -Force | Out-Null
New-ItemProperty -Path $edge -Name 'BuiltInDnsClientEnabled' -Value 0 -PropertyType DWord -Force | Out-Null
$dnsKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient'
New-Item -Path $dnsKey -Force | Out-Null
New-ItemProperty -Path $dnsKey -Name 'DisableSmartNameResolution' -Value 1 -PropertyType DWord -Force | Out-Null
Log '已写入 Edge / DNS 注册表策略'

# ---- 5) 配套脚本 + kill-switch -------------------------------------------
New-Item -ItemType Directory -Force -Path $Tools | Out-Null
Copy-Item (Join-Path $Root 'scripts\*.ps1') $Tools -Force
$ks = Join-Path $Tools 'claude-killswitch.ps1'
& $PS -NoProfile -ExecutionPolicy Bypass -File $ks -Action Apply | Out-Host
if ($LASTEXITCODE -ne 0) { Log ('kill-switch 返回 ' + $LASTEXITCODE + '（无 Claude 时会 SKIP；有 Claude 时看上面的 RESULT）') }

# ---- 6) 计划任务 ----------------------------------------------------------
function Reg-Task($Name, $Script, $Arguments, [int]$RepeatMinutes, [string]$RunAs = 'SYSTEM', [switch]$WithAppxEventTrigger) {
    $action = New-ScheduledTaskAction -Execute $PS -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $Script + '" ' + $Arguments)
    $t1 = New-ScheduledTaskTrigger -AtLogOn
    $t2 = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $RepeatMinutes)
    $triggers = @($t1, $t2)
    if ($WithAppxEventTrigger) {
        try {
            $cimCls = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler -ErrorAction Stop
            $evTrig = New-CimInstance -CimClass $cimCls -ClientOnly
            $evTrig.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-AppXDeploymentServer/Operational"><Select Path="Microsoft-Windows-AppXDeploymentServer/Operational">*[System[(EventID=400 or EventID=854)]]</Select></Query></QueryList>'
            $evTrig.Enabled = $true
            $triggers += $evTrig
        } catch {
            Log ('警告：未能附加 AppX 事件触发器（保留定时兜底）：' + $_.Exception.Message)
        }
    }
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances Queue -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
    if ($RunAs -eq 'SYSTEM') {
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    } else {
        # kill-switch 要读取当前用户的 Appx 安装路径，不能以 SYSTEM 运行
        $principal = New-ScheduledTaskPrincipal -UserId $RunAs -LogonType Interactive -RunLevel Highest
    }
    Register-ScheduledTask -TaskName $Name -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Force | Out-Null
    Log ('计划任务已注册：' + $Name + '（运行身份：' + $RunAs + '）')
}
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Reg-Task 'Clash-TunDnsShield' (Join-Path $Tools 'tun-dns-shield.ps1') '-Action Apply' 1
Reg-Task 'Claude-KillSwitch-Repair' (Join-Path $Tools 'claude-killswitch.ps1') '-Action Repair' 2 $me -WithAppxEventTrigger
try { & (Join-Path $Tools 'tun-dns-shield.ps1') -Action Apply | Out-Host } catch { Log ('DNS shield 跳过: ' + $_.Exception.Message) }

# ---- 7) 启动 --------------------------------------------------------------
# 不要从提权的 PowerShell 直接 Start-Process：那会让 Verge 以管理员身份运行。
# 交给已登录用户的 explorer.exe 启动，保持普通权限（TUN 由服务模式负责）。
if (Get-Process clash-verge -ErrorAction SilentlyContinue) {
    Log 'Clash Verge 已在运行，跳过启动'
} else {
    Start-Process explorer.exe -ArgumentList ('"' + $Exe + '"')
    Log '已通过 Explorer 以普通权限启动 Clash Verge'
}
Log '完成。请打开 Verge：'
Log '  1) 选中 profiles.yaml 里 current 指向的那个 profile（生成的 local profile）'
Log '  2) 若提示安装服务 / TUN 需要管理员权限，点允许'
Log '  3) 确认 TUN 开、系统代理关'
Log '然后运行 .\verify-new-machine.ps1 验收。'
