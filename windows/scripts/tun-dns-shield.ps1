# TUN DNS Shield — 代理 TUN 存在时，把物理网卡 DNS 指向 TUN DNS；TUN 消失时恢复 DHCP。
# 目的：阻止 Windows 解析器 / Chromium 内置解析器并行查询校园网 DNS 造成 DNS 泄漏。
# 用法： -Action Apply|Status|Remove     由计划任务每 1 分钟执行 Apply
param(
    [ValidateSet('Apply','Status','Remove')]
    [string]$Action = 'Apply'
)

$ErrorActionPreference = 'SilentlyContinue'
$LogDir = 'C:\ProgramData\TunDnsShield'
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$LogPath = Join-Path $LogDir 'shield.log'

function Write-Log([string]$msg) {
    $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $msg
    Add-Content -Path $LogPath -Value $line -Encoding UTF8
}

$TunName = 'Meta'
$TunDns  = '198.18.0.2'

$tun = Get-NetAdapter -Name $TunName -ErrorAction SilentlyContinue
$tunUp = ($null -ne $tun -and $tun.Status -eq 'Up')

# TUN 在，还要确认它的 DNS 真能应答，避免客户端崩溃留下僵尸网卡时把整机 DNS 弄坏
$dnsAlive = $false
if ($tunUp) {
    try {
        Resolve-DnsName -Name 'www.baidu.com' -Server $TunDns -DnsOnly -QuickTimeout -ErrorAction Stop | Out-Null
        $dnsAlive = $true
    } catch { $dnsAlive = $false }
}

# 物理网卡 = 非虚拟、非 TUN、已连接
$phys = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
    $_.Status -eq 'Up' -and -not $_.Virtual -and $_.Name -ne $TunName -and $_.InterfaceDescription -notmatch 'Tailscale'
})
$physCount = $phys.Count

if ($Action -eq 'Status') {
    $out = "tunUp=$tunUp tunDnsAlive=$dnsAlive physicalCount=$physCount"
    foreach ($a in $phys) {
        $d = (Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses
        $out += " | " + $a.Name + " dns=" + ($d -join ',')
    }
    $out
    return
}

if ($Action -eq 'Remove') {
    foreach ($a in $phys) {
        $d = (Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses
        if ($d -contains $TunDns) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses | Out-Null
            Write-Log ("REMOVE: " + $a.Name + " DNS reset to DHCP (was " + ($d -join ',') + ")")
        }
    }
    Write-Log 'REMOVE: done'
    'removed'
    return
}

# Apply
if ($tunUp -and $dnsAlive) {
    foreach ($a in $phys) {
        $d = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
        if (-not ($d.Count -eq 1 -and $d[0] -eq $TunDns)) {
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $TunDns | Out-Null
            Write-Log ("SHIELD: " + $a.Name + " DNS " + ($d -join ',') + " -> " + $TunDns)
        }
    }
} else {
    $needRestore = @()
    foreach ($a in $phys) {
        $d = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
        if ($d -contains $TunDns) { $needRestore += $a }
    }
    if ($needRestore.Count -gt 0) {
        $ksScript = Join-Path $PSScriptRoot 'claude-killswitch.ps1'
        if (Test-Path -LiteralPath $ksScript) {
            try {
                $cmd = "& '" + $ksScript.Replace("'", "''") + "' -Action Repair"
                $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
                $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
                & $psExe -NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64 2>&1 | Out-Null
                Write-Log ("KILLSWITCH_PRE_RESTORE: exit=" + $LASTEXITCODE)
            } catch {
                Write-Log ("KILLSWITCH_PRE_RESTORE_ERR: " + $_.Exception.Message)
            }
        }
        foreach ($a in $needRestore) {
            $d = @((Get-DnsClientServerAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
            Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses | Out-Null
            Write-Log ("RESTORE: " + $a.Name + " DNS reset to DHCP (tunUp=$tunUp dnsAlive=$dnsAlive, was " + ($d -join ',') + ")")
        }
    }
}
