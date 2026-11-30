<#
.SYNOPSIS
  DevTools 时区/语言覆盖助手：给专用浏览器的每个 page target 下发
  Emulation.setTimezoneOverride / setLocaleOverride。

.DESCRIPTION
  Chromium 在 Windows 上不读 TZ 环境变量，--timezone-for-testing 之类也不生效，
  只有 CDP 这条路可靠。覆盖只在会话存续期间有效，所以连上后要保持连接，
  target 更替（新标签、浏览器自我重启）时重新挂。

.EXAMPLE
  powershell -File web-tz-agent.ps1 -Port 51234 -Timezone America/Los_Angeles -Locale en-US
#>
param(
    [Parameter(Mandatory = $true)][int]$Port,
    [Parameter(Mandatory = $true)][string]$Timezone,
    [string]$Locale = 'en-US'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$sessions = @{}
$misses = 0
$deadline = (Get-Date).AddSeconds(45)

function Send-Command($Socket, [string]$Json) {
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Json)
        $segment = [System.ArraySegment[byte]]::new($bytes)
        $task = $Socket.SendAsync($segment, [Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None)
        [void]$task.Wait(2000)
    } catch { }
}

function Close-All {
    foreach ($key in @($sessions.Keys)) {
        try { $sessions[$key].Dispose() } catch { }
        $sessions.Remove($key)
    }
}

while ($true) {
    $targets = $null
    try {
        $targets = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/json/list" -f $Port) -TimeoutSec 2 -UseBasicParsing
        $misses = 0
    } catch {
        $misses++
        # 浏览器整个没了：连续失败一段时间就退出，别留孤儿进程
        if ($misses -gt 20 -and (Get-Date) -gt $deadline) { break }
        Start-Sleep -Milliseconds 800
        continue
    }

    $alive = @{}
    foreach ($t in @($targets)) {
        if ([string]$t.type -ne 'page') { continue }
        if (-not $t.webSocketDebuggerUrl) { continue }
        $id = [string]$t.id
        if (-not $id) { continue }
        $alive[$id] = $true
        if ($sessions.ContainsKey($id)) { continue }

        $ws = $null
        try {
            $ws = New-Object System.Net.WebSockets.ClientWebSocket
            $cts = New-Object Threading.CancellationTokenSource
            $cts.CancelAfter(3000)
            [void]$ws.ConnectAsync([Uri]$t.webSocketDebuggerUrl, $cts.Token).Wait(4000)
            if ($ws.State -ne [System.Net.WebSockets.WebSocketState]::Open) { throw 'ws not open' }
            Send-Command $ws ('{"id":1,"method":"Emulation.setTimezoneOverride","params":{"timezoneId":"' + $Timezone + '"}}')
            Send-Command $ws ('{"id":2,"method":"Emulation.setLocaleOverride","params":{"locale":"' + $Locale + '"}}')
            $sessions[$id] = $ws
        } catch {
            if ($ws) { try { $ws.Dispose() } catch { } }
        }
    }

    foreach ($key in @($sessions.Keys)) {
        if (-not $alive.ContainsKey($key)) {
            try { $sessions[$key].Dispose() } catch { }
            $sessions.Remove($key)
        }
    }

    Start-Sleep -Milliseconds 1000
}

Close-All
exit 0
