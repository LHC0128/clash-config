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
    [switch]$IncludeStandIn,
    [switch]$ForceFull
)

$ErrorActionPreference = 'Stop'

$TunAlias    = 'Meta'
$AllowGroup  = 'Claude-KillSwitch-Allow'
$BlockGroup  = 'Claude-KillSwitch-Block'
$StandGroup  = 'Claude-KillSwitch-StandIn'
$ManagedGroups = @($AllowGroup, $BlockGroup, $StandGroup)
$AnthropicRanges = @('160.79.104.0/21', '2607:6bc0::/32')
$LogDir = Join-Path $env:ProgramData 'ClaudeKillSwitch'
$LogFile = Join-Path $LogDir 'killswitch.log'
$StateFile = Join-Path $LogDir 'state.json'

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
    $appxRoots = New-Object System.Collections.ArrayList

    # 1) MSIX / Store Claude Desktop:
    #    -AllUsers is required when the scheduled task runs as SYSTEM (otherwise
    #    Get-AppxPackage returns empty for per-user Store packages).
    $pkgs = @()
    try { $pkgs += @(Get-AppxPackage -AllUsers -Name Claude -ErrorAction SilentlyContinue) } catch { }
    try { $pkgs += @(Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue) } catch { }
    foreach ($pkg in $pkgs) {
        if ($pkg -and $pkg.InstallLocation -and (Test-Path -LiteralPath $pkg.InstallLocation)) {
            [void]$appxRoots.Add($pkg.InstallLocation)
        }
    }

    # Fallback: scan WindowsApps\Claude_* only if Appx queries found nothing
    if ($appxRoots.Count -eq 0) {
        $winApps = Join-Path $env:ProgramFiles 'WindowsApps'
        try {
            if (Test-Path -LiteralPath $winApps) {
                foreach ($dir in @(Get-ChildItem -LiteralPath $winApps -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue)) {
                    if (Test-Path -LiteralPath (Join-Path $dir.FullName 'app\claude.exe')) {
                        [void]$appxRoots.Add($dir.FullName)
                    }
                }
            }
        } catch { }
    }

    foreach ($root in @($appxRoots | Sort-Object -Unique)) {
        $found = @()
        try {
            $found = @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.exe' -File -ErrorAction SilentlyContinue)
        } catch { }
        foreach ($f in $found) {
            [void]$out.Add($f.FullName)
        }
        # Safety net in case recursive listing is partially restricted
        foreach ($rel in @('app\claude.exe', 'app\resources\cowork-svc.exe')) {
            $p = Join-Path $root $rel
            if (Test-Path -LiteralPath $p) { [void]$out.Add($p) }
        }
    }

    # 2) Non-MSIX / standalone Claude Desktop installations (including per-user
    #    profiles when this script is invoked under SYSTEM)
    $desktopDirs = New-Object System.Collections.ArrayList
    foreach ($d in @(
        (Join-Path $env:ProgramFiles 'Claude'),
        (Join-Path $env:LOCALAPPDATA 'Programs\Claude'),
        (Join-Path $env:LOCALAPPDATA 'AnthropicClaude')
    )) {
        if ($d -and (Test-Path -LiteralPath $d)) { [void]$desktopDirs.Add($d) }
    }
    $usersRoot = Join-Path $env:SystemDrive 'Users'
    if (Test-Path -LiteralPath $usersRoot) {
        foreach ($u in @(Get-ChildItem -LiteralPath $usersRoot -Directory -ErrorAction SilentlyContinue)) {
            foreach ($sub in @('AppData\Local\Programs\Claude', 'AppData\Local\AnthropicClaude')) {
                $cand = Join-Path $u.FullName $sub
                if (Test-Path -LiteralPath $cand) { [void]$desktopDirs.Add($cand) }
            }
        }
    }
    foreach ($d in @($desktopDirs | Sort-Object -Unique)) {
        foreach ($f in @(Get-ChildItem -LiteralPath $d -Recurse -Filter '*.exe' -File -ErrorAction SilentlyContinue)) {
            [void]$out.Add($f.FullName)
        }
    }

    # 3) Native Claude Code binary (npm-installed node.exe shim is NOT covered on
    #    purpose: blocking node.exe would affect unrelated Node programs).
    $cc = Get-Command claude -ErrorAction SilentlyContinue
    if ($cc -and $cc.Source -and $cc.Source.ToLower().EndsWith('.exe')) {
        if (Test-Path -LiteralPath $cc.Source) { [void]$out.Add($cc.Source) }
    }
    if (Test-Path -LiteralPath $usersRoot) {
        foreach ($u in @(Get-ChildItem -LiteralPath $usersRoot -Directory -ErrorAction SilentlyContinue)) {
            $ccExe = Join-Path $u.FullName '.local\bin\claude.exe'
            if (Test-Path -LiteralPath $ccExe) { [void]$out.Add($ccExe) }
            $ccVerDir = Join-Path $u.FullName '.local\share\claude\versions'
            if (Test-Path -LiteralPath $ccVerDir) {
                foreach ($f in @(Get-ChildItem -LiteralPath $ccVerDir -Recurse -Filter '*.exe' -File -ErrorAction SilentlyContinue)) {
                    [void]$out.Add($f.FullName)
                }
            }
        }
    }

    # 4) Running Claude processes (safety net if Anthropic changes install dirs)
    $sharedRuntimes = @('node.exe', 'powershell.exe', 'pwsh.exe', 'cmd.exe')
    foreach ($proc in @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessName -match '(?i)^(claude|claude-code|claudecode|claude_desktop|claude-desktop|cowork-svc)$'
    })) {
        try {
            $procPath = $proc.Path
            if (-not $procPath -and $proc.MainModule) { $procPath = $proc.MainModule.FileName }
            if ($procPath -and $procPath.ToLower().EndsWith('.exe')) {
                $leaf = [System.IO.Path]::GetFileName($procPath).ToLower()
                if (($sharedRuntimes -notcontains $leaf) -and (Test-Path -LiteralPath $procPath)) {
                    [void]$out.Add($procPath)
                }
            }
        } catch { }
    }

    return @($out | Sort-Object -Unique)
}

function Get-ClaudeCodeNote {
    $cc = Get-Command claude -ErrorAction SilentlyContinue
    if ($cc) {
        if ($cc.Source -and $cc.Source.ToLower().EndsWith('.exe')) { return 'claude code: native exe ' + $cc.Source }
        return 'claude code: npm/node based (' + $cc.Source + ') -> NOT covered, node.exe is shared'
    }
    $usersRoot = Join-Path $env:SystemDrive 'Users'
    if (Test-Path -LiteralPath $usersRoot) {
        $hits = @()
        foreach ($u in @(Get-ChildItem -LiteralPath $usersRoot -Directory -ErrorAction SilentlyContinue)) {
            $p = Join-Path $u.FullName '.local\bin\claude.exe'
            if (Test-Path -LiteralPath $p) { $hits += $p }
        }
        if ($hits.Count -gt 0) { return 'claude code: native exe ' + ($hits -join ', ') }
    }
    return 'claude code: not installed'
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
    $res = @()
    foreach ($g in $ManagedGroups) {
        $r = @(Get-NetFirewallRule -Group $g -ErrorAction SilentlyContinue)
        if ($r.Count -gt 0) { $res += $r }
    }
    return $res
}

function Normalize-RemoteAddress([string]$remote) {
    if ([string]::IsNullOrWhiteSpace($remote)) { return 'any' }
    $parts = @()
    foreach ($item in ($remote -split ',')) {
        $s = $item.Trim().ToLower()
        if (-not $s) { continue }
        if ($s -match '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$') {
            $ip = $Matches[1]
            $mask = $Matches[2]
            $bits = 0
            foreach ($oct in ($mask -split '\.')) {
                $v = [int]$oct
                while ($v -gt 0) {
                    $bits += ($v -band 1)
                    $v = $v -shr 1
                }
            }
            $s = $ip + '/' + $bits
        }
        $parts += $s
    }
    if ($parts.Count -eq 0) { return 'any' }
    return (($parts | Sort-Object -Unique) -join ',')
}

function Get-RuleKey([string]$action, [string]$program, [string]$alias, [string]$remote = 'Any') {
    if ([string]::IsNullOrWhiteSpace($program)) { $program = 'Any' }
    $normRemote = Normalize-RemoteAddress $remote
    return ($action.ToLower() + '|' + $program.ToLower() + '|' + $alias.ToLower() + '|' + $normRemote)
}

function Get-EnvFingerprint($programs, $phys) {
    $progPart = ((@($programs) | Sort-Object -Unique) -join ';').ToLower()
    $physPart = ((@($phys) | Sort-Object -Unique) -join ';').ToLower()
    $cidrPart = ((@($AnthropicRanges) | Sort-Object -Unique) -join ';').ToLower()
    $raw = 'v2|' + $progPart + '||' + $physPart + '||' + $cidrPart
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($raw)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLower()
    } finally {
        $sha.Dispose()
    }
}

function Save-KsState([string]$fp) {
    try {
        if (-not (Test-Path -LiteralPath $LogDir)) {
            New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
        }
        $payload = [ordered]@{
            fingerprint = $fp
            verifiedAt  = [DateTimeOffset]::UtcNow.ToString('o')
        } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText($StateFile, $payload, [System.Text.UTF8Encoding]::new($false))
    } catch { }
}

function Test-KsStateFresh([string]$fp, [int]$maxAgeMinutes = 30) {
    try {
        if (-not (Test-Path -LiteralPath $StateFile)) { return $false }
        $raw = [System.IO.File]::ReadAllText($StateFile, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
        $s = $raw | ConvertFrom-Json
        if (-not $s -or $s.fingerprint -ne $fp -or -not $s.verifiedAt) { return $false }
        $verified = [DateTimeOffset]::Parse([string]$s.verifiedAt)
        return (([DateTimeOffset]::UtcNow - $verified).TotalMinutes -lt $maxAgeMinutes)
    } catch {
        return $false
    }
}

function Get-DesiredRules {
    $desired = @()
    $programs = Get-KillSwitchPrograms
    $phys = Get-PhysicalAliases

    foreach ($prog in $programs) {
        $desired += [pscustomobject]@{ Action = 'Allow'; Program = $prog; Alias = $TunAlias; Remote = 'Any'; Group = $AllowGroup }
        foreach ($al in $phys) {
            $desired += [pscustomobject]@{ Action = 'Block'; Program = $prog; Alias = $al; Remote = 'Any'; Group = $BlockGroup }
        }
    }

    # Path-independent zero-window safety net for Anthropic dedicated IP ranges
    foreach ($al in $phys) {
        foreach ($cidr in $AnthropicRanges) {
            $desired += [pscustomobject]@{ Action = 'Block'; Program = 'Any'; Alias = $al; Remote = $cidr; Group = $BlockGroup }
        }
    }

    if ($IncludeStandIn) {
        $stand = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (Test-Path -LiteralPath $stand) {
            $desired += [pscustomobject]@{ Action = 'Allow'; Program = $stand; Alias = $TunAlias; Remote = 'Any'; Group = $StandGroup }
            foreach ($al in $phys) {
                $desired += [pscustomobject]@{ Action = 'Block'; Program = $stand; Alias = $al; Remote = 'Any'; Group = $StandGroup }
            }
        }
    }
    return $desired
}

function Get-ExistingRuleMap {
    $map = @{}
    $rules = @(Get-ManagedRules)
    if ($rules.Count -eq 0) { return $map }

    $appMap = @{}
    foreach ($x in @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue)) {
        if ($x -and $x.InstanceID) { $appMap[[string]$x.InstanceID] = [string]$x.Program }
    }
    $ifMap = @{}
    foreach ($x in @(Get-NetFirewallInterfaceFilter -ErrorAction SilentlyContinue)) {
        if ($x -and $x.InstanceID -and $x.InterfaceAlias) {
            $ifMap[[string]$x.InstanceID] = [string](@($x.InterfaceAlias)[0])
        }
    }
    $afMap = @{}
    foreach ($x in @(Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue)) {
        if ($x -and $x.InstanceID -and $x.RemoteAddress) {
            $ra = @($x.RemoteAddress | Where-Object { $_ })
            if ($ra.Count -gt 0) { $afMap[[string]$x.InstanceID] = ($ra -join ',') }
        }
    }

    foreach ($r in $rules) {
        $id = [string]$r.Name
        $prog = if ($appMap.ContainsKey($id) -and $appMap[$id]) { $appMap[$id] } else { 'Any' }
        $alias = if ($ifMap.ContainsKey($id) -and $ifMap[$id]) { $ifMap[$id] } else { 'Any' }
        $remote = if ($afMap.ContainsKey($id) -and $afMap[$id]) { $afMap[$id] } else { 'Any' }
        $key = Get-RuleKey ([string]$r.Action) $prog $alias $remote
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
        $k = Get-RuleKey $d.Action $d.Program $d.Alias $d.Remote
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
        Write-KsLog 'no Claude programs detected; applying Anthropic IP range rules only (preserving existing program rules)'
        $missingTargets = @($drift.Missing | Where-Object { $_.Program -eq 'Any' })
        $staleTargets = @()
        foreach ($k in $drift.Existing.Keys) {
            if ($k -like '*|any|*' -and ($drift.Stale -contains $drift.Existing[$k])) {
                $staleTargets += $drift.Existing[$k]
            }
        }
    } else {
        $missingTargets = $drift.Missing
        $staleTargets = $drift.Stale
        Write-KsLog ('programs: ' + ($programs -join '; '))
    }

    Write-KsLog ('physical adapters: ' + ($phys -join '; '))
    Write-KsLog ('desired=' + $drift.Desired.Count + ' missing=' + $missingTargets.Count + ' stale=' + $staleTargets.Count)

    foreach ($d in $missingTargets) {
        if ($d.Program -eq 'Any') {
            $name = 'KS-' + $d.Action + '-AnthropicIP-' + ($d.Remote -replace '[:/]', '_') + '-' + $d.Alias
        } else {
            $leaf = [System.IO.Path]::GetFileName($d.Program)
            $name = 'KS-' + $d.Action + '-' + $leaf + '-' + $d.Alias
        }
        $params = @{
            DisplayName    = $name
            Group          = $d.Group
            Direction      = 'Outbound'
            Action         = $d.Action
            InterfaceAlias = $d.Alias
            Profile        = 'Any'
            Enabled        = 'True'
            ErrorAction    = 'Stop'
        }
        if ($d.Program -ne 'Any') { $params['Program'] = $d.Program }
        if ($d.Remote -ne 'Any') { $params['RemoteAddress'] = $d.Remote }
        try {
            New-NetFirewallRule @params | Out-Null
        } catch {
            Write-KsLog ('create failed ' + $name + ' : ' + $_.Exception.Message)
        }
    }

    if ($staleTargets.Count -gt 0) { Remove-Rules $staleTargets }
    foreach ($r in $drift.Disabled) {
        try { Set-NetFirewallRule -Name $r.Name -Enabled True -ErrorAction Stop } catch { }
    }

    $after = Get-Drift
    $clean = ($after.Missing.Count -eq 0 -and $after.Disabled.Count -eq 0 -and $phys.Count -gt 0 -and ($programs.Count -eq 0 -or $after.Stale.Count -eq 0))
    if ($clean -and -not $IncludeStandIn) {
        Save-KsState (Get-EnvFingerprint $programs $phys)
    }
    Write-KsLog ('after: missing=' + $after.Missing.Count + ' stale=' + $after.Stale.Count)
    return $after
}

function Invoke-Verify {
    $drift = Get-Drift
    $programs = Get-KillSwitchPrograms
    $phys = Get-PhysicalAliases

    if ($programs.Count -eq 0) {
        $rangeMissing = @($drift.Missing | Where-Object { $_.Program -eq 'Any' })
        $ok = ($rangeMissing.Count -eq 0 -and $drift.Disabled.Count -eq 0 -and $phys.Count -gt 0)
        Write-Host '--- Claude Kill-Switch status ---'
        Write-Host 'programs          : 0 (no Claude installation found; ranges-only)'
        Write-Host ('physical adapters : ' + ($phys -join ', '))
        Write-Host ('tun adapter       : ' + $TunAlias + ' (present=' + [bool](Get-NetAdapter -Name $TunAlias -ErrorAction SilentlyContinue) + ')')
        Write-Host ('anthropic ranges  : ' + ($AnthropicRanges -join ', '))
        Write-Host ('missing (ranges)  : ' + $rangeMissing.Count)
        Write-Host ('disabled          : ' + $drift.Disabled.Count)
        Write-Host ('RESULT            : ' + $(if ($ok) { 'OK' } else { 'DRIFT' }))
        Write-KsLog ('verify result=' + $(if ($ok) { 'OK' } else { 'DRIFT' }) + ' (ranges-only) missing=' + $rangeMissing.Count)
        if ($ok -and -not $IncludeStandIn) {
            Save-KsState (Get-EnvFingerprint $programs $phys)
        }
        if (-not $ok) { exit 1 }
        exit 0
    }

    $ok = ($drift.Missing.Count -eq 0 -and $drift.Stale.Count -eq 0 -and $drift.Disabled.Count -eq 0 -and $phys.Count -gt 0)

    Write-Host '--- Claude Kill-Switch status ---'
    Write-Host ('programs          : ' + $programs.Count)
    foreach ($p in $programs) { Write-Host ('  ' + $p) }
    Write-Host ('physical adapters : ' + ($phys -join ', '))
    Write-Host ('tun adapter       : ' + $TunAlias + ' (present=' + [bool](Get-NetAdapter -Name $TunAlias -ErrorAction SilentlyContinue) + ')')
    Write-Host ('anthropic ranges  : ' + ($AnthropicRanges -join ', '))
    Write-Host ('desired rules     : ' + $drift.Desired.Count)
    Write-Host ('missing           : ' + $drift.Missing.Count)
    Write-Host ('stale             : ' + $drift.Stale.Count)
    Write-Host ('disabled          : ' + $drift.Disabled.Count)
    Write-Host ('stand-in          : ' + $IncludeStandIn)
    Write-Host ('claude code       : ' + (Get-ClaudeCodeNote))
    Write-Host ('RESULT            : ' + $(if ($ok) { 'OK' } else { 'DRIFT' }))
    Write-KsLog ('verify result=' + $(if ($ok) { 'OK' } else { 'DRIFT' }) + ' missing=' + $drift.Missing.Count + ' stale=' + $drift.Stale.Count)
    if ($ok -and -not $IncludeStandIn) {
        Save-KsState (Get-EnvFingerprint $programs $phys)
    }
    if (-not $ok) { exit 1 }
}

function Invoke-Remove {
    $rules = Get-ManagedRules
    Remove-Rules $rules
    Remove-Item -LiteralPath $StateFile -Force -ErrorAction SilentlyContinue
    Write-KsLog ('removed ' + @($rules).Count + ' rules')
    Write-Host ('removed ' + @($rules).Count + ' rules')
}

switch ($Action) {
    'Apply'  { Invoke-Apply | Out-Null; Invoke-Verify }
    'Repair' {
        if (-not $ForceFull -and -not $IncludeStandIn) {
            $programsFast = Get-KillSwitchPrograms
            $physFast = Get-PhysicalAliases
            $fpFast = Get-EnvFingerprint $programsFast $physFast
            if (Test-KsStateFresh $fpFast 30) {
                Write-Host 'RESULT            : OK (fast-cache)'
                exit 0
            }
            Write-KsLog 'fingerprint changed or periodic full check due -> verifying'
        }
        $drift = Get-Drift
        $programs = Get-KillSwitchPrograms
        if ($programs.Count -eq 0) {
            $rangeMissing = @($drift.Missing | Where-Object { $_.Program -eq 'Any' })
            $needsRepair = ($rangeMissing.Count -gt 0 -or $drift.Disabled.Count -gt 0)
        } else {
            $needsRepair = ($drift.Missing.Count -gt 0 -or $drift.Stale.Count -gt 0 -or $drift.Disabled.Count -gt 0)
        }
        if ($needsRepair) {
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
