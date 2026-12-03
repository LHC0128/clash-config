#Requires -Version 5.1
<#
.SYNOPSIS
  准备到 VPS 的 SSH 登录：生成密钥、写 ~/.ssh/config 别名；给了密码就顺便把公钥装到 VPS。

.DESCRIPTION
  两种用法：

  A. 只生成密钥（不带 -SshPassword）
     在 %USERPROFILE%\.ssh\id_ed25519_clash 生成 ed25519 密钥（已有就复用），
     写好 ~/.ssh/config 的 Host <Alias>，然后验证 ssh <Alias> 是否免密可用。
     公钥还没被 VPS 接受时，脚本会打印一条命令，让用户在 VPS 面板的网页终端里粘一次。

  B. 连密码一起给（-SshPassword）
     自动把公钥追加到 VPS 的 ~/.ssh/authorized_keys，然后用密钥验证登录：
       1) Posh-SSH 模块（首次自动安装，非交互，agent 可用）；
       2) 打开一个控制台窗口，让用户在窗口里输一次密码；
       3) 都不行就打印手动命令。
     密码只在这一次命令里用：不写文件、不进日志、不进 config.local.json。

  成功后，后面所有脚本都可以用 ssh <Alias> / scp <Alias>:...，不再需要密码。

  退出码：0 = 密钥已可用；2 = 公钥还没装到 VPS（见打印的命令）；1 = 参数 / 环境错误。

.EXAMPLE
  .\scripts\Add-SshKey.ps1 -VpsHost 192.0.2.10 -SshUser root -SshPort 22

.EXAMPLE
  .\scripts\Add-SshKey.ps1 -VpsHost 192.0.2.10 -SshUser root -SshPassword 'VPS 密码'

.EXAMPLE
  .\scripts\Add-SshKey.ps1 -VpsHost 192.0.2.10 -Method manual
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$VpsHost,
    [string]$SshUser = 'root',
    [int]$SshPort = 22,
    [string]$SshPassword = '',
    [string]$Alias = 'clash-vps',
    [string]$KeyPath = '',
    [string]$SshConfigPath = '',
    [ValidateSet('auto', 'posh-ssh', 'interactive', 'manual')][string]$Method = 'auto',
    [int]$InteractiveTimeoutSec = 180
)

$ErrorActionPreference = 'Stop'

function Log([string]$m) { Write-Host ('[ssh-key] ' + $m) }
function Fail([string]$m) { Write-Host ('[ssh-key] ' + $m) -ForegroundColor Red; exit 1 }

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

$homeDir = $env:USERPROFILE
if (-not $homeDir) { $homeDir = [Environment]::GetFolderPath('UserProfile') }
if (-not $KeyPath) { $KeyPath = Join-Path $homeDir '.ssh\id_ed25519_clash' }
if (-not $SshConfigPath) { $SshConfigPath = Join-Path $homeDir '.ssh\config' }
$KeyPath = [IO.Path]::GetFullPath($KeyPath)
$SshConfig = [IO.Path]::GetFullPath($SshConfigPath)

if (-not $VpsHost) { Fail '缺少 -VpsHost' }
if ($VpsHost -match '^203\.0\.113\.|^198\.51\.100\.') { Fail ('VpsHost 还是文档示例：' + $VpsHost) }
if ($SshUser -notmatch '^[A-Za-z0-9._-]+$') { Fail ('SSH 用户名不合法：' + $SshUser) }
if ($SshPort -lt 1 -or $SshPort -gt 65535) { Fail ('SSH 端口不合法：' + $SshPort) }
if ($Alias -notmatch '^[A-Za-z0-9._-]+$') { Fail ('Alias 只能包含字母、数字、点、下划线、短横线：' + $Alias) }

function Get-Exe([string]$name) {
    $c = Get-Command ($name + '.exe') -ErrorAction SilentlyContinue
    if (-not $c) { $c = Get-Command $name -ErrorAction SilentlyContinue }
    if ($c) { return $c.Source }
    return $null
}

$ssh = Get-Exe 'ssh'
$keygen = Get-Exe 'ssh-keygen'
if (-not $ssh) { Fail '找不到 ssh.exe：设置 → 应用 → 可选功能 → 添加「OpenSSH 客户端」，然后重开终端。' }
if (-not $keygen) { Fail '找不到 ssh-keygen.exe：同上，安装 OpenSSH 客户端。' }

# ---- 1) 密钥 ---------------------------------------------------------------
$keyDir = Split-Path -Parent $KeyPath
if (-not (Test-Path -LiteralPath $keyDir)) { New-Item -ItemType Directory -Force -Path $keyDir | Out-Null }

if (-not (Test-Path -LiteralPath $KeyPath)) {
    Log ('生成密钥：' + $KeyPath)
    & $keygen -q -t ed25519 -f $KeyPath -N '""' -C ('clash-' + $env:COMPUTERNAME) | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $KeyPath)) { Fail 'ssh-keygen 生成密钥失败。' }
} else {
    Log ('复用已有密钥：' + $KeyPath)
}
$pubPath = $KeyPath + '.pub'
if (-not (Test-Path -LiteralPath $pubPath)) { Fail ('缺少公钥文件：' + $pubPath) }
$pub = (Get-Content -LiteralPath $pubPath -Raw).Trim()
if (-not $pub) { Fail ('公钥文件是空的：' + $pubPath) }

# ---- 2) ~/.ssh/config 别名 -------------------------------------------------
$StartMarker = '# >>> Clash config: ' + $Alias + ' >>>'
$EndMarker = '# <<< Clash config: ' + $Alias + ' <<<'
$CRLF = [string][char]13 + [string][char]10

$configDir = Split-Path -Parent $SshConfig
if (-not (Test-Path -LiteralPath $configDir)) { New-Item -ItemType Directory -Force -Path $configDir | Out-Null }

$text = ''
if (Test-Path -LiteralPath $SshConfig) { $text = [IO.File]::ReadAllText($SshConfig) }

$marked = '(?ms)^' + [regex]::Escape($StartMarker) + '\s*.*?^' + [regex]::Escape($EndMarker) + '\s*\r?\n?'
$text = [regex]::Replace($text, $marked, '')
$bare = '(?ms)^Host\s+' + [regex]::Escape($Alias) + '\s*\r?\n(?:[ \t]+.*(?:\r?\n|$))*'
$text = [regex]::Replace($text, $bare, '')
$text = $text.TrimEnd()

$keyForConfig = $KeyPath.Replace('\', '/')
$blockLines = @(
    $StartMarker,
    ('Host ' + $Alias),
    ('    HostName ' + $VpsHost),
    ('    User ' + $SshUser),
    ('    Port ' + $SshPort),
    ('    IdentityFile ' + $keyForConfig),
    '    IdentitiesOnly yes',
    '    PreferredAuthentications publickey',
    '    ConnectTimeout 15',
    '    ServerAliveInterval 30',
    '    ServerAliveCountMax 3',
    $EndMarker
)
$block = $blockLines -join $CRLF
if ($text) { $newText = $text + $CRLF + $CRLF + $block + $CRLF }
else { $newText = $block + $CRLF }
[IO.File]::WriteAllText($SshConfig, $newText, (New-Object Text.UTF8Encoding($false)))
Log ('已写入别名：' + $SshConfig + ' 的 Host ' + $Alias)

# ---- 3) 验证密钥登录 -------------------------------------------------------
function Test-KeyLogin {
    $sshArgs = @(
        '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '-o', 'StrictHostKeyChecking=accept-new',
        '-p', [string]$SshPort, '-i', $KeyPath, '-o', 'IdentitiesOnly=yes',
        ($SshUser + '@' + $VpsHost), 'echo SSH_KEY_OK'
    )
    $res = Invoke-Native $ssh $sshArgs
    if ($res.Code -eq 0 -and $res.Text -match 'SSH_KEY_OK') { return @{ Ok = $true; Output = $res.Text } }
    return @{ Ok = $false; Output = $res.Text; ExitCode = $res.Code }
}

$remoteCmd = "umask 077; mkdir -p ~/.ssh; chmod 700 ~/.ssh; touch ~/.ssh/authorized_keys; chmod 600 ~/.ssh/authorized_keys; grep -qxF '$pub' ~/.ssh/authorized_keys || printf '%s\n' '$pub' >> ~/.ssh/authorized_keys; echo SSH_KEY_OK"

function Install-KeyWithPoshSsh {
    if (-not (Get-Module -ListAvailable -Name Posh-SSH)) {
        Log '安装 Posh-SSH 模块（CurrentUser，只需一次）'
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        } catch { }
        Install-Module Posh-SSH -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop
    }
    Import-Module Posh-SSH -ErrorAction Stop
    $sec = ConvertTo-SecureString $SshPassword -AsPlainText -Force
    $cred = New-Object System.Management.Automation.PSCredential($SshUser, $sec)
    $session = New-SSHSession -ComputerName $VpsHost -Port $SshPort -Credential $cred -AcceptKey -ErrorAction Stop
    try {
        $res = Invoke-SSHCommand -SessionId $session.SessionId -Command $remoteCmd -ErrorAction Stop
        $outText = ($res.Output | Out-String)
        return ($res.ExitStatus -eq 0 -and $outText -match 'SSH_KEY_OK')
    } finally {
        Remove-SSHSession -SessionId $session.SessionId -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    }
}

function Install-KeyInteractive {
    Log '打开一个新窗口；在里面输入 VPS 登录密码（只需一次，输入时不回显）'
    $argString = '-p ' + $SshPort + ' -o StrictHostKeyChecking=accept-new ' + $SshUser + '@' + $VpsHost + ' "' + $remoteCmd + '"'
    $proc = Start-Process -FilePath $ssh -ArgumentList $argString -PassThru -WindowStyle Normal
    if (-not $proc.WaitForExit($InteractiveTimeoutSec * 1000)) {
        try { $proc.Kill() } catch { }
        Log ('等待 ' + $InteractiveTimeoutSec + ' 秒仍未完成：窗口可能没弹出来，改用手动方式。')
        return $false
    }
    return ($proc.ExitCode -eq 0)
}

$ready = (Test-KeyLogin).Ok
if (-not $ready -and $SshPassword -and $Method -ne 'manual') {
    $installed = $false
    if ($Method -eq 'auto' -or $Method -eq 'posh-ssh') {
        try {
            $installed = Install-KeyWithPoshSsh
            if ($installed) { Log 'Posh-SSH：公钥已写入 VPS' }
            else { Log 'Posh-SSH：命令没返回成功，继续试下一种方式' }
        } catch {
            Log ('Posh-SSH 方式失败：' + $_.Exception.Message)
        }
    }
    if (-not $installed -and ($Method -eq 'auto' -or $Method -eq 'interactive')) {
        try {
            $installed = Install-KeyInteractive
            if ($installed) { Log '控制台窗口：公钥已写入 VPS' }
        } catch {
            Log ('控制台窗口方式失败：' + $_.Exception.Message)
        }
    }
    if ($installed) { $ready = (Test-KeyLogin).Ok }
}

if (-not $ready) { $ready = (Test-KeyLogin).Ok }

if ($ready) {
    Log ('SSH 密钥登录成功：ssh ' + $Alias)
    Write-Host ('[ssh-key] READY alias=' + $Alias + ' key=' + $KeyPath)
    exit 0
}

# ---- 4) 公钥还没装上：打印手动命令 ----------------------------------------
$quotedPub = $pub
Write-Host ''
Write-Host '公钥还没有被 VPS 接受。任选一种，做完重跑本脚本（不加 -SshPassword）验证：' -ForegroundColor Yellow
Write-Host ''
Write-Host 'A) VPS 服务商面板 → Console / VNC / 网页终端，用 root 登录后粘贴：' -ForegroundColor Cyan
Write-Host ('   mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo ''' + $quotedPub + ''' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys')
Write-Host ''
Write-Host 'B) 在另一台已经能 ssh 这台 VPS 的电脑上执行：' -ForegroundColor Cyan
Write-Host ('   ssh -p ' + $SshPort + ' ' + $SshUser + '@' + $VpsHost + ' "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo ''' + $quotedPub + ''' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"')
Write-Host ''
Write-Host 'C) VPS 还允许密码登录时，在你自己的 PowerShell 窗口里执行（会提示输入密码）：' -ForegroundColor Cyan
Write-Host ('   type "' + $pubPath + '" | ssh -p ' + $SshPort + ' ' + $SshUser + '@' + $VpsHost + ' "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"')
Write-Host ''
Write-Host ('公钥文件：' + $pubPath) -ForegroundColor DarkGray
Write-Host ('装好后重跑：.\scripts\Add-SshKey.ps1 -VpsHost ' + $VpsHost + ' -SshUser ' + $SshUser + ' -SshPort ' + $SshPort) -ForegroundColor Yellow
Write-Host ('[ssh-key] NOT_READY alias=' + $Alias + ' key=' + $KeyPath)
exit 2
