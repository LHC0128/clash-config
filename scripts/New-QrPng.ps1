#Requires -Version 5.1
<#
.SYNOPSIS
  离线生成二维码 PNG（QR Code，Byte 模式，版本 1-20，纠错 L/M/Q/H）。

.DESCRIPTION
  给 build/client/xray-qr.png 这类用途：不联网、不依赖 Python/Java/第三方 DLL，
  Windows PowerShell 5.1 和 PowerShell 7 都能跑。只实现本项目需要的最小集：
    - Byte 模式（UTF-8 编码）
    - 版本 1-20（Byte 模式约 600 字节，vless:// 链接足够）
    - 自动选版本、自动选掩码（按标准惩罚分）
  Reed-Solomon、格式信息、版本信息、掩码都在本文件里算，依据 ISO/IEC 18004。

.PARAMETER Text
  要编码的文本。
.PARAMETER TextPath
  从 UTF-8 文件读文本（避免命令行转义问题）。
.PARAMETER Path
  输出 PNG 路径。
.PARAMETER Ecc
  纠错等级，默认 M。
.PARAMETER Scale
  每个模块占多少像素，默认 8。
.PARAMETER QuietZone
  四周静区模块数，默认 4。

.EXAMPLE
  .\scripts\New-QrPng.ps1 -Text 'vless://...' -Path .\xray-qr.png

.EXAMPLE
  # 在别的脚本里复用
  . .\scripts\New-QrPng.ps1
  New-QrPng -Text $link -Path $png -Scale 10
#>
[CmdletBinding()]
param(
    [string]$Text = '',
    [string]$TextPath = '',
    [string]$Path = '',
    [ValidateSet('L', 'M', 'Q', 'H')][string]$Ecc = 'M',
    [int]$Scale = 8,
    [int]$QuietZone = 4
)

# ---- GF(256) ---------------------------------------------------------------
$script:QrGfExp = New-Object 'int[]' 512
$script:QrGfLog = New-Object 'int[]' 256
$qx = 1
for ($qi = 0; $qi -lt 255; $qi++) {
    $script:QrGfExp[$qi] = $qx
    $script:QrGfLog[$qx] = $qi
    $qx = $qx -shl 1
    if ($qx -band 0x100) { $qx = $qx -bxor 0x11D }
}
for ($qi = 255; $qi -lt 512; $qi++) { $script:QrGfExp[$qi] = $script:QrGfExp[$qi - 255] }

function Get-QrGfMul([int]$a, [int]$b) {
    if ($a -eq 0 -or $b -eq 0) { return 0 }
    return $script:QrGfExp[$script:QrGfLog[$a] + $script:QrGfLog[$b]]
}

function Get-QrRawDataModules([int]$ver) {
    $result = (16 * $ver + 128) * $ver + 64
    if ($ver -ge 2) {
        $numAlign = [int][Math]::Floor($ver / 7) + 2
        $result = $result - ((25 * $numAlign - 10) * $numAlign - 55)
        if ($ver -ge 7) { $result = $result - 36 }
    }
    return $result
}

function Get-QrBlocks([int]$ver, [int]$eccIndex) {
    $entries = $script:QrRsBlocks[$ver][$eccIndex]
    $blocks = New-Object System.Collections.ArrayList
    foreach ($e in $entries) {
        for ($i = 0; $i -lt $e[0]; $i++) { [void]$blocks.Add(@($e[1], $e[2])) }
    }
    return $blocks
}

function Get-QrBit([int]$value, [int]$index) { return (($value -shr $index) -band 1) }

function Add-QrBits($list, [int]$value, [int]$count) {
    for ($i = $count - 1; $i -ge 0; $i--) { [void]$list.Add((($value -shr $i) -band 1)) }
}

function Get-QrRsRemainder([byte[]]$data, [int]$eccLen) {
    $gen = New-Object 'int[]' 1
    $gen[0] = 1
    for ($i = 0; $i -lt $eccLen; $i++) {
        $factor = $script:QrGfExp[$i]
        $next = New-Object 'int[]' ($gen.Length + 1)
        for ($j = 0; $j -lt $gen.Length; $j++) {
            $next[$j] = $next[$j] -bxor $gen[$j]
            $next[$j + 1] = $next[$j + 1] -bxor (Get-QrGfMul $gen[$j] $factor)
        }
        $gen = $next
    }

    $rem = New-Object 'int[]' $eccLen
    foreach ($b in $data) {
        $factor = $b -bxor $rem[0]
        for ($i = 0; $i -lt ($eccLen - 1); $i++) { $rem[$i] = $rem[$i + 1] }
        $rem[$eccLen - 1] = 0
        for ($i = 0; $i -lt $eccLen; $i++) {
            $rem[$i] = $rem[$i] -bxor (Get-QrGfMul $factor $gen[$i + 1])
        }
    }
    $out = New-Object 'byte[]' $eccLen
    for ($i = 0; $i -lt $eccLen; $i++) { $out[$i] = [byte]$rem[$i] }
    return $out
}

function Test-QrMask([int]$x, [int]$y, [int]$mask) {
    switch ($mask) {
        0 { return ((($x + $y) % 2) -eq 0) }
        1 { return (($y % 2) -eq 0) }
        2 { return (($x % 3) -eq 0) }
        3 { return ((($x + $y) % 3) -eq 0) }
        4 { return ((([Math]::Floor($y / 2) + [Math]::Floor($x / 3)) % 2) -eq 0) }
        5 { return ((($x * $y) % 2) + (($x * $y) % 3) -eq 0) }
        6 { return (((($x * $y) % 2) + (($x * $y) % 3)) % 2) -eq 0 }
        7 { return (((($x + $y) % 2) + (($x * $y) % 3)) % 2) -eq 0 }
    }
    return $false
}

function Write-QrFormat([int[]]$m, [int]$size, [int]$eccIndex, [int]$mask) {
    $formatBits = @(1, 0, 3, 2)[$eccIndex]
    $data = ($formatBits -shl 3) -bor $mask
    $rem = $data
    for ($i = 0; $i -lt 10; $i++) { $rem = ($rem -shl 1) -bxor (($rem -shr 9) * 0x537) }
    $bits = (($data -shl 10) -bor $rem) -bxor 0x5412

    for ($i = 0; $i -lt 6; $i++) { $m[$i * $size + 8] = Get-QrBit $bits $i }
    $m[7 * $size + 8] = Get-QrBit $bits 6
    $m[8 * $size + 8] = Get-QrBit $bits 7
    $m[8 * $size + 7] = Get-QrBit $bits 8
    for ($i = 9; $i -lt 15; $i++) { $m[8 * $size + (14 - $i)] = Get-QrBit $bits $i }
    for ($i = 0; $i -lt 8; $i++) { $m[8 * $size + ($size - 1 - $i)] = Get-QrBit $bits $i }
    for ($i = 8; $i -lt 15; $i++) { $m[($size - 15 + $i) * $size + 8] = Get-QrBit $bits $i }
    $m[($size - 8) * $size + 8] = 1
}

function Write-QrVersion([int[]]$m, [int]$size, [int]$ver) {
    $rem = $ver
    for ($i = 0; $i -lt 12; $i++) { $rem = ($rem -shl 1) -bxor (($rem -shr 11) * 0x1F25) }
    $bits = ($ver -shl 12) -bor $rem
    for ($i = 0; $i -lt 18; $i++) {
        $bit = Get-QrBit $bits $i
        $a = $size - 11 + ($i % 3)
        $b = [int][Math]::Floor($i / 3)
        $m[$b * $size + $a] = $bit
        $m[$a * $size + $b] = $bit
    }
}

function Get-QrPenalty([int[]]$m, [int]$size) {
    $penalty = 0
    for ($y = 0; $y -lt $size; $y++) {
        $runColor = -1
        $runLen = 0
        for ($x = 0; $x -lt $size; $x++) {
            $c = $m[$y * $size + $x]
            if ($c -eq $runColor) {
                $runLen++
            } else {
                if ($runLen -ge 5) { $penalty += 3 + ($runLen - 5) }
                $runColor = $c
                $runLen = 1
            }
        }
        if ($runLen -ge 5) { $penalty += 3 + ($runLen - 5) }
    }
    for ($x = 0; $x -lt $size; $x++) {
        $runColor = -1
        $runLen = 0
        for ($y = 0; $y -lt $size; $y++) {
            $c = $m[$y * $size + $x]
            if ($c -eq $runColor) {
                $runLen++
            } else {
                if ($runLen -ge 5) { $penalty += 3 + ($runLen - 5) }
                $runColor = $c
                $runLen = 1
            }
        }
        if ($runLen -ge 5) { $penalty += 3 + ($runLen - 5) }
    }
    for ($y = 0; $y -lt ($size - 1); $y++) {
        for ($x = 0; $x -lt ($size - 1); $x++) {
            $c = $m[$y * $size + $x]
            if ($c -eq $m[$y * $size + $x + 1] -and $c -eq $m[($y + 1) * $size + $x] -and $c -eq $m[($y + 1) * $size + $x + 1]) {
                $penalty += 3
            }
        }
    }
    $rule3 = [regex]'10111010000|00001011101'
    for ($y = 0; $y -lt $size; $y++) {
        $row = New-Object System.Text.StringBuilder
        for ($x = 0; $x -lt $size; $x++) { [void]$row.Append($m[$y * $size + $x]) }
        $penalty += 40 * $rule3.Matches($row.ToString()).Count
    }
    for ($x = 0; $x -lt $size; $x++) {
        $col = New-Object System.Text.StringBuilder
        for ($y = 0; $y -lt $size; $y++) { [void]$col.Append($m[$y * $size + $x]) }
        $penalty += 40 * $rule3.Matches($col.ToString()).Count
    }
    $dark = 0
    for ($i = 0; $i -lt $m.Length; $i++) { if ($m[$i] -eq 1) { $dark++ } }
    $ratio = ($dark * 100.0) / ($size * $size)
    $penalty += [int][Math]::Floor([Math]::Abs($ratio - 50) / 5) * 10
    return $penalty
}

function New-QrMatrix {
    param([byte[]]$Data, [int]$EccIndex, [int]$Mask = -1)

    $ver = 0
    $blocks = $null
    $dataCodewords = 0
    foreach ($v in 1..20) {
        $bl = Get-QrBlocks $v $EccIndex
        $cw = 0
        foreach ($b in $bl) { $cw += $b[0] }
        $ccBits = 8
        if ($v -ge 10) { $ccBits = 16 }
        if ((4 + $ccBits + 8 * $Data.Length) -le ($cw * 8)) {
            $ver = $v
            $blocks = $bl
            $dataCodewords = $cw
            break
        }
    }
    if (-not $ver) { throw ('内容太长，放不进 QR 版本 1-20（' + $Data.Length + ' 字节）') }

    $ccBits = 8
    if ($ver -ge 10) { $ccBits = 16 }
    $bits = New-Object 'System.Collections.Generic.List[int]'
    Add-QrBits $bits 4 4
    Add-QrBits $bits $Data.Length $ccBits
    foreach ($b in $Data) { Add-QrBits $bits $b 8 }
    $capBits = $dataCodewords * 8
    $term = [Math]::Min(4, $capBits - $bits.Count)
    for ($i = 0; $i -lt $term; $i++) { [void]$bits.Add(0) }
    while (($bits.Count % 8) -ne 0) { [void]$bits.Add(0) }
    $dataBytes = New-Object 'System.Collections.Generic.List[byte]'
    for ($i = 0; $i -lt $bits.Count; $i += 8) {
        $val = 0
        for ($j = 0; $j -lt 8; $j++) { $val = ($val -shl 1) -bor $bits[$i + $j] }
        [void]$dataBytes.Add([byte]$val)
    }
    $pad = 0
    while ($dataBytes.Count -lt $dataCodewords) {
        if (($pad % 2) -eq 0) { [void]$dataBytes.Add(0xEC) } else { [void]$dataBytes.Add(0x11) }
        $pad++
    }
    $dataArr = $dataBytes.ToArray()

    $dataBlocks = New-Object System.Collections.ArrayList
    $eccBlocks = New-Object System.Collections.ArrayList
    $offset = 0
    $eccLen = 0
    foreach ($b in $blocks) {
        $len = $b[0]
        $eccLen = $b[1]
        $blk = New-Object 'byte[]' $len
        [Array]::Copy($dataArr, $offset, $blk, 0, $len)
        $offset += $len
        [void]$dataBlocks.Add($blk)
        [void]$eccBlocks.Add((Get-QrRsRemainder $blk $eccLen))
    }

    $maxData = 0
    foreach ($blk in $dataBlocks) { if ($blk.Length -gt $maxData) { $maxData = $blk.Length } }
    $codewords = New-Object 'System.Collections.Generic.List[byte]'
    for ($i = 0; $i -lt $maxData; $i++) {
        foreach ($blk in $dataBlocks) { if ($i -lt $blk.Length) { [void]$codewords.Add($blk[$i]) } }
    }
    for ($i = 0; $i -lt $eccLen; $i++) {
        foreach ($blk in $eccBlocks) { [void]$codewords.Add($blk[$i]) }
    }

    $size = 17 + 4 * $ver
    $base = New-Object 'int[]' ($size * $size)
    for ($i = 0; $i -lt $base.Length; $i++) { $base[$i] = -1 }

    foreach ($p in @(@(3, 3), @(($size - 4), 3), @(3, ($size - 4)))) {
        for ($dy = -4; $dy -le 4; $dy++) {
            for ($dx = -4; $dx -le 4; $dx++) {
                $x = $p[0] + $dx
                $y = $p[1] + $dy
                if ($x -ge 0 -and $x -lt $size -and $y -ge 0 -and $y -lt $size) {
                    $dist = [Math]::Max([Math]::Abs($dx), [Math]::Abs($dy))
                    if ($dist -ne 2 -and $dist -ne 4) { $base[$y * $size + $x] = 1 } else { $base[$y * $size + $x] = 0 }
                }
            }
        }
    }

    for ($i = 8; $i -lt ($size - 8); $i++) {
        $v = 0
        if (($i % 2) -eq 0) { $v = 1 }
        $base[6 * $size + $i] = $v
        $base[$i * $size + 6] = $v
    }

    $alignPos = $script:QrPatternPositions[$ver]
    $alignCount = $alignPos.Count
    for ($ai = 0; $ai -lt $alignCount; $ai++) {
        for ($aj = 0; $aj -lt $alignCount; $aj++) {
            if (($ai -eq 0 -and $aj -eq 0) -or ($ai -eq 0 -and $aj -eq ($alignCount - 1)) -or ($ai -eq ($alignCount - 1) -and $aj -eq 0)) { continue }
            $cx = $alignPos[$ai]
            $cy = $alignPos[$aj]
            for ($dy = -2; $dy -le 2; $dy++) {
                for ($dx = -2; $dx -le 2; $dx++) {
                    $dist = [Math]::Max([Math]::Abs($dx), [Math]::Abs($dy))
                    if ($dist -ne 1) { $base[($cy + $dy) * $size + ($cx + $dx)] = 1 } else { $base[($cy + $dy) * $size + ($cx + $dx)] = 0 }
                }
            }
        }
    }

    Write-QrFormat $base $size $EccIndex 0
    if ($ver -ge 7) { Write-QrVersion $base $size $ver }

    $allBits = New-Object 'System.Collections.Generic.List[int]'
    foreach ($b in $codewords) { Add-QrBits $allBits $b 8 }
    $totalBits = $allBits.Count

    $best = $null
    $bestMask = 0
    $bestPenalty = [int]::MaxValue
    $maskList = @(0, 1, 2, 3, 4, 5, 6, 7)
    if ($Mask -ge 0) { $maskList = @($Mask) }
    foreach ($mask in $maskList) {
        $m = New-Object 'int[]' $base.Length
        [Array]::Copy($base, $m, $base.Length)
        $bitIndex = 0
        for ($right = $size - 1; $right -ge 1; $right -= 2) {
            if ($right -eq 6) { $right = 5 }
            for ($vert = 0; $vert -lt $size; $vert++) {
                for ($j = 0; $j -lt 2; $j++) {
                    $x = $right - $j
                    $upward = (((($right + 1) -band 2)) -eq 0)
                    $y = $vert
                    if ($upward) { $y = $size - 1 - $vert }
                    $idx = $y * $size + $x
                    if ($m[$idx] -eq -1) {
                        $bit = 0
                        if ($bitIndex -lt $totalBits) { $bit = $allBits[$bitIndex]; $bitIndex++ }
                        if (Test-QrMask $x $y $mask) { $bit = $bit -bxor 1 }
                        $m[$idx] = $bit
                    }
                }
            }
        }
        Write-QrFormat $m $size $EccIndex $mask
        $pen = Get-QrPenalty $m $size
        if ($pen -lt $bestPenalty) {
            $bestPenalty = $pen
            $bestMask = $mask
            $best = $m
        }
    }

    return [pscustomobject]@{
        Size    = $size
        Modules = $best
        Version = $ver
        Mask    = $bestMask
        Ecc     = $EccIndex
    }
}

function Save-QrPng {
    param($Matrix, [string]$Path, [int]$Scale = 8, [int]$QuietZone = 4)

    if ($Scale -lt 1 -or $Scale -gt 64) { throw ('-Scale 超出范围（1-64）：' + $Scale) }
    if ($QuietZone -lt 0 -or $QuietZone -gt 16) { throw ('-QuietZone 超出范围（0-16）：' + $QuietZone) }

    try { Add-Type -AssemblyName System.Drawing -ErrorAction Stop } catch {
        throw '加载 System.Drawing 失败：这个功能需要 Windows / .NET Framework。'
    }

    $size = $Matrix.Size
    $pixels = ($size + 2 * $QuietZone) * $Scale
    $bmp = New-Object System.Drawing.Bitmap($pixels, $pixels, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::White)
        $brush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::Black)
        try {
            for ($y = 0; $y -lt $size; $y++) {
                for ($x = 0; $x -lt $size; $x++) {
                    if ($Matrix.Modules[$y * $size + $x] -eq 1) {
                        $px = ($x + $QuietZone) * $Scale
                        $py = ($y + $QuietZone) * $Scale
                        $g.FillRectangle($brush, $px, $py, $Scale, $Scale)
                    }
                }
            }
        } finally {
            $brush.Dispose()
        }
    } finally {
        $g.Dispose()
    }

    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    return $Path
}

function New-QrPng {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][string]$Path,
        [ValidateSet('L', 'M', 'Q', 'H')][string]$Ecc = 'M',
        [int]$Scale = 8,
        [int]$QuietZone = 4
    )
    $eccIndex = @{ 'L' = 0; 'M' = 1; 'Q' = 2; 'H' = 3 }[$Ecc]
    $qr = New-QrMatrix -Data ([Text.Encoding]::UTF8.GetBytes($Text)) -EccIndex $eccIndex
    $null = Save-QrPng -Matrix $qr -Path $Path -Scale $Scale -QuietZone $QuietZone
    return [pscustomobject]@{ Path = $Path; Version = $qr.Version; Mask = $qr.Mask; Ecc = $Ecc; Pixels = (($qr.Size + 2 * $QuietZone) * $Scale) }
}

# ---- 标准 RS 分块表（版本 1-20 × L/M/Q/H，来自 ISO/IEC 18004 表 9） ----------
$script:QrRsBlocks = @{
    1 = @(@(@(1,19,7)), @(@(1,16,10)), @(@(1,13,13)), @(@(1,9,17)))
    2 = @(@(@(1,34,10)), @(@(1,28,16)), @(@(1,22,22)), @(@(1,16,28)))
    3 = @(@(@(1,55,15)), @(@(1,44,26)), @(@(2,17,18)), @(@(2,13,22)))
    4 = @(@(@(1,80,20)), @(@(2,32,18)), @(@(2,24,26)), @(@(4,9,16)))
    5 = @(@(@(1,108,26)), @(@(2,43,24)), @(@(2,15,18),@(2,16,18)), @(@(2,11,22),@(2,12,22)))
    6 = @(@(@(2,68,18)), @(@(4,27,16)), @(@(4,19,24)), @(@(4,15,28)))
    7 = @(@(@(2,78,20)), @(@(4,31,18)), @(@(2,14,18),@(4,15,18)), @(@(4,13,26),@(1,14,26)))
    8 = @(@(@(2,97,24)), @(@(2,38,22),@(2,39,22)), @(@(4,18,22),@(2,19,22)), @(@(4,14,26),@(2,15,26)))
    9 = @(@(@(2,116,30)), @(@(3,36,22),@(2,37,22)), @(@(4,16,20),@(4,17,20)), @(@(4,12,24),@(4,13,24)))
    10 = @(@(@(2,68,18),@(2,69,18)), @(@(4,43,26),@(1,44,26)), @(@(6,19,24),@(2,20,24)), @(@(6,15,28),@(2,16,28)))
    11 = @(@(@(4,81,20)), @(@(1,50,30),@(4,51,30)), @(@(4,22,28),@(4,23,28)), @(@(3,12,24),@(8,13,24)))
    12 = @(@(@(2,92,24),@(2,93,24)), @(@(6,36,22),@(2,37,22)), @(@(4,20,26),@(6,21,26)), @(@(7,14,28),@(4,15,28)))
    13 = @(@(@(4,107,26)), @(@(8,37,22),@(1,38,22)), @(@(8,20,24),@(4,21,24)), @(@(12,11,22),@(4,12,22)))
    14 = @(@(@(3,115,30),@(1,116,30)), @(@(4,40,24),@(5,41,24)), @(@(11,16,20),@(5,17,20)), @(@(11,12,24),@(5,13,24)))
    15 = @(@(@(5,87,22),@(1,88,22)), @(@(5,41,24),@(5,42,24)), @(@(5,24,30),@(7,25,30)), @(@(11,12,24),@(7,13,24)))
    16 = @(@(@(5,98,24),@(1,99,24)), @(@(7,45,28),@(3,46,28)), @(@(15,19,24),@(2,20,24)), @(@(3,15,30),@(13,16,30)))
    17 = @(@(@(1,107,28),@(5,108,28)), @(@(10,46,28),@(1,47,28)), @(@(1,22,28),@(15,23,28)), @(@(2,14,28),@(17,15,28)))
    18 = @(@(@(5,120,30),@(1,121,30)), @(@(9,43,26),@(4,44,26)), @(@(17,22,28),@(1,23,28)), @(@(2,14,28),@(19,15,28)))
    19 = @(@(@(3,113,28),@(4,114,28)), @(@(3,44,26),@(11,45,26)), @(@(17,21,26),@(4,22,26)), @(@(9,13,26),@(16,14,26)))
    20 = @(@(@(3,107,28),@(5,108,28)), @(@(3,41,26),@(13,42,26)), @(@(15,24,30),@(5,25,30)), @(@(15,15,28),@(10,16,28)))
}

$script:QrPatternPositions = @{
    1 = @()
    2 = @(6,18)
    3 = @(6,22)
    4 = @(6,26)
    5 = @(6,30)
    6 = @(6,34)
    7 = @(6,22,38)
    8 = @(6,24,42)
    9 = @(6,26,46)
    10 = @(6,28,50)
    11 = @(6,30,54)
    12 = @(6,32,58)
    13 = @(6,34,62)
    14 = @(6,26,46,66)
    15 = @(6,26,48,70)
    16 = @(6,26,50,74)
    17 = @(6,30,54,78)
    18 = @(6,30,56,82)
    19 = @(6,30,58,86)
    20 = @(6,34,62,90)
}
# ---- 直接运行时生成 -------------------------------------------------------
if ($Path -and ($Text -or $TextPath)) {
    if (-not $Text) {
        if (-not (Test-Path -LiteralPath $TextPath)) { throw ('找不到 -TextPath：' + $TextPath) }
        $Text = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $TextPath).Path, [Text.Encoding]::UTF8)
        $Text = $Text.TrimEnd([char[]]@(13, 10))
    }
    $null = New-QrPng -Text $Text -Path $Path -Ecc $Ecc -Scale $Scale -QuietZone $QuietZone
}
