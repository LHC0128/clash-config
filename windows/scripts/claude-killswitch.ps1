# Claude Kill-Switch (Windows Defender Firewall)
# Goal: Claude Desktop / Claude Code may only egress through the proxy TUN adapter.
#       If the proxy client is not running, crashes, or TUN is down, all their
#       connections FAIL (fail-closed) instead of leaking via the physical NIC.
# Scope: only the listed programs. Other programs, system proxy and the proxy
#        client settings are NOT touched.
#
# Usage:
#   -Action Apply    reconcile firewall rules to current environment
#   -Action Verify   report drift only (exit 0 = ok, 1 = drift)
#   -Action Repair   verify, then apply only when drift is detected (for scheduler)
#   -Action Status   human readable summary
#   -Action Remove   delete all rules created by this script
#
# Optional: -IncludeStandIn also applies the same mechanism to curl.exe, used
# only for the staged acceptance test (see claude-killswitch-verify.ps1).

param(
    [ValidateSet('Apply', 'Verify', 'Repair', 'Status', 'Remove')]
    [string]$Action = 'Verify',
    [switch]$IncludeStandIn
)

$ErrorActionPreference = 'Stop'

$TunAlias    = 'Meta'
$AllowGroup  = 'Claude-KillSwitch-Allow'
$BlockGroup  = 'Claude-KillSwitch-Block'
$StandGroup  = 'Claude-KillSwitch-StandIn'
$ManagedGroups = @($AllowGroup, $BlockGroup, $StandGroup)
$LogDir = Join-Path $env:ProgramData 'ClaudeKillSwitch'
$LogFile = Join-Path $LogDir 'killswitch.log'

function Write-KsLog([string]$msg) {
    try {
        if (-not (Test-Path -LiteralPath $LogDir)) {
            New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
        }
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' [' + $Action + '] ' + $msg
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch { }
}

# --- programs that must be pinned to the TUN adapter -------------------------
function Get-KillSwitchPrograms {
    $out = New-Object System.Collections.ArrayList

    $pkg = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue
    if ($pkg -and $pkg.InstallLocation) {
        foreach ($rel in @('app\claude.exe', 'app\resources\cowork-svc.exe')) {
            $p = Join-Path $pkg.InstallLocation $rel
            if (Test-Path -LiteralPath $p) { [void]$out.Add($p) }
        }
    } else {
        foreach ($p in @(
            (Join-Path $env:ProgramFiles 'Claude\Claude.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Claude\Claude.exe')
        )) {
            if (Test-Path -LiteralPath $p) { [void]$out.Add($p) }
        }
    }

    # Native Claude Code binary (npm-installed node.exe shim is NOT covered on
    # purpose: blocking node.exe would affect unrelated Node programs).
    $cc = Get-Command claude -ErrorAction SilentlyContinue
    if ($cc -and $cc.Source -and $cc.Source.ToLower().EndsWith('.exe')) {
        if (Test-Path -LiteralPath $cc.Source) { [void]$out.Add($cc.Source) }
    }

    return @($out | Sort-Object -Unique)
}

function Get-ClaudeCodeNote {
    $cc = Get-Command claude -ErrorAction SilentlyContinue
    if (-not $cc) { return 'claude code: not installed' }
    if ($cc.Source -and $cc.Source.ToLower().EndsWith('.exe')) { return 'claude code: native exe ' + $cc.Source }
    return 'claude code: npm/node based (' + $cc.Source + ') -> NOT covered, node.exe is shared'
}

# --- physical network adapters (everything except the proxy TUN) --------------
function Get-PhysicalAliases {
    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue
    $res = @()
    foreach ($a in $adapters) {
        if (-not $a.Name) { continue }
        if ($a.Name -eq $TunAlias) { continue }
        $desc = [string]$a.InterfaceDescription
        if ($desc -match '(?i)(TAP-|TUN|WireGuard|Tailscale|OpenVPN|Meta Tunnel|Wintun|sing-box)') { continue }
        $res += $a.Name
    }
    return @($res | Sort-Object -Unique)
}

function Get-ManagedRules {
    $all = Get-NetFirewallRule -ErrorAction SilentlyContinue
    return @($all | Where-Object { $ManagedGroups -contains [string]$_.Group })
}

function Get-RuleKey([string]$action, [string]$program, [string]$alias) {
    return ($action.ToLower() + '|' + $program.ToLower() + '|' + $alias.ToLower())
}

function Get-DesiredRules {
    $desired = @()
    $programs = Get-KillSwitchPrograms
    $phys = Get-PhysicalAliases

    foreach ($prog in $programs) {
        $desired += [pscustomobject]@{ Action = 'Allow'; Program = $prog; Alias = $TunAlias; Group = $AllowGroup }
        foreach ($al in $phys) {
            $desired += [pscustomobject]@{ Action = 'Block'; Program = $prog; Alias = $al; Group = $BlockGroup }
        }
    }

    if ($IncludeStandIn) {
        $stand = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (Test-Path -LiteralPath $stand) {
            $desired += [pscustomobject]@{ Action = 'Allow'; Program = $stand; Alias = $TunAlias; Group = $StandGroup }
            foreach ($al in $phys) {
                $desired += [pscustomobject]@{ Action = 'Block'; Program = $stand; Alias = $al; Group = $StandGroup }
            }
        }
    }
    return $desired
}

function Get-ExistingRuleMap {
    $map = @{}
    foreach ($r in (Get-ManagedRules)) {
        $prog = ''
        try { $prog = [string]($r | Get-NetFirewallApplicationFilter).Program } catch { }
        if (-not $prog) { $prog = 'Any' }
        $alias = 'Any'
        try {
            $if = ($r | Get-NetFirewallInterfaceFilter)
            if ($if -and $if.InterfaceAlias) { $alias = [string](@($if.InterfaceAlias)[0]) }
        } catch { }
        $key = Get-RuleKey ([string]$r.Action) $prog $alias
        if (-not $map.ContainsKey($key)) { $map[$key] = $r }
    }
    return $map
}

function Get-Drift {
    $desired = Get-DesiredRules
    $existing = Get-ExistingRuleMap
    $missing = @()
    $desiredKeys = @{}
    foreach ($d in $desired) {
        $k = Get-RuleKey $d.Action $d.Program $d.Alias
        $desiredKeys[$k] = $true
        if (-not $existing.ContainsKey($k)) { $missing += $d }
    }
    $stale = @()
    foreach ($k in $existing.Keys) {
        if (-not $desiredKeys.ContainsKey($k)) { $stale += $existing[$k] }
    }
    $disabled = @($existing.Values | Where-Object { $_.Enabled -ne 'True' })
    return [pscustomobject]@{
        Desired  = $desired
        Existing = $existing
        Missing  = $missing
        Stale    = $stale
        Disabled = $disabled
    }
}

function Remove-Rules($rules) {
    foreach ($r in $rules) {
        try { Remove-NetFirewallRule -Name $r.Name -ErrorAction Stop } catch { }
    }
}

function Invoke-Apply {
    $drift = Get-Drift
    $programs = Get-KillSwitchPrograms
    $phys = Get-PhysicalAliases

    if ($programs.Count -eq 0) {
        Write-KsLog 'no Claude programs detected; skip apply (keep existing rules)'
        Write-Host '--- Claude Kill-Switch apply skipped: no Claude installation found ---'
        return
    }

    Write-KsLog ('programs: ' + ($programs -join '; '))
    Write-KsLog ('physical adapters: ' + ($phys -join '; '))
    Write-KsLog ('desired=' + $drift.Desired.Count + ' missing=' + $drift.Missing.Count + ' stale=' + $drift.Stale.Count)

    foreach ($d in $drift.Missing) {
        $leaf = [System.IO.Path]::GetFileName($d.Program)
        $aliasTag = $d.Alias
        $name = 'KS-' + $d.Action + '-' + $leaf + '-' + $aliasTag
        try {
            New-NetFirewallRule -DisplayName $name -Group $d.Group -Direction Outbound `
                -Action $d.Action -Program $d.Program -InterfaceAlias $d.Alias `
                -Profile Any -Enabled True -ErrorAction Stop | Out-Null
        } catch {
            Write-KsLog ('create failed ' + $name + ' : ' + $_.Exception.Message)
        }
    }

    if ($drift.Stale.Count -gt 0) { Remove-Rules $drift.Stale }
    foreach ($r in $drift.Disabled) {
        try { Set-NetFirewallRule -Name $r.Name -Enabled True -ErrorAction Stop } catch { }
    }

    $after = Get-Drift
    Write-KsLog ('after: missing=' + $after.Missing.Count + ' stale=' + $after.Stale.Count)
    return $after
}

function Invoke-Verify {
    $drift = Get-Drift
    $programs = Get-KillSwitchPrograms
    $phys = Get-PhysicalAliases

    if ($programs.Count -eq 0) {
        Write-Host '--- Claude Kill-Switch status ---'
        Write-Host 'programs          : 0 (no Claude installation found)'
        Write-Host ('physical adapters : ' + ($phys -join ', '))
        Write-Host ('tun adapter       : ' + $TunAlias + ' (present=' + [bool](Get-NetAdapter -Name $TunAlias -ErrorAction SilentlyContinue) + ')')
        Write-Host 'RESULT            : SKIP'
        Write-KsLog 'verify result=SKIP (no programs)'
        exit 0
    }

    $ok = ($drift.Missing.Count -eq 0 -and $drift.Stale.Count -eq 0 -and $drift.Disabled.Count -eq 0 -and $phys.Count -gt 0)

    Write-Host '--- Claude Kill-Switch status ---'
    Write-Host ('programs          : ' + $programs.Count)
    foreach ($p in $programs) { Write-Host ('  ' + $p) }
    Write-Host ('physical adapters : ' + ($phys -join ', '))
    Write-Host ('tun adapter       : ' + $TunAlias + ' (present=' + [bool](Get-NetAdapter -Name $TunAlias -ErrorAction SilentlyContinue) + ')')
    Write-Host ('desired rules     : ' + $drift.Desired.Count)
    Write-Host ('missing           : ' + $drift.Missing.Count)
    Write-Host ('stale             : ' + $drift.Stale.Count)
    Write-Host ('disabled          : ' + $drift.Disabled.Count)
    Write-Host ('stand-in          : ' + $IncludeStandIn)
    Write-Host ('claude code       : ' + (Get-ClaudeCodeNote))
    Write-Host ('RESULT            : ' + $(if ($ok) { 'OK' } else { 'DRIFT' }))
    Write-KsLog ('verify result=' + $(if ($ok) { 'OK' } else { 'DRIFT' }) + ' missing=' + $drift.Missing.Count + ' stale=' + $drift.Stale.Count)
    if (-not $ok) { exit 1 }
}

function Invoke-Remove {
    $rules = Get-ManagedRules
    Remove-Rules $rules
    Write-KsLog ('removed ' + @($rules).Count + ' rules')
    Write-Host ('removed ' + @($rules).Count + ' rules')
}

switch ($Action) {
    'Apply'  { Invoke-Apply | Out-Null; Invoke-Verify }
    'Repair' {
        $drift = Get-Drift
        if ($drift.Missing.Count -gt 0 -or $drift.Stale.Count -gt 0 -or $drift.Disabled.Count -gt 0) {
            Write-KsLog 'drift detected -> repairing'
            Invoke-Apply | Out-Null
        } else {
            Write-KsLog 'no drift'
        }
        Invoke-Verify
    }
    'Verify' { Invoke-Verify }
    'Status' { Invoke-Verify }
    'Remove' { Invoke-Remove }
}
