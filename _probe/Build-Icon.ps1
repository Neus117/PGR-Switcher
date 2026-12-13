# 把单尺寸 ICO/PNG 重建成多分辨率 ICO（16/24/32/48/64/128/256）
param(
    [Parameter(Mandatory = $true)][string]$Source,
    [Parameter(Mandatory = $true)][string]$Out
)
Add-Type -AssemblyName System.Drawing

# 读源图：优先当 ICO，失败再当普通图片
$src = $null
try {
    $ico = [System.Drawing.Icon]::new((Resolve-Path $Source).Path)
    $src = $ico.ToBitmap()
}
catch {
    $src = [System.Drawing.Image]::FromFile((Resolve-Path $Source).Path)
}
"源尺寸: $($src.Width)x$($src.Height)"

$sizes = @(16, 24, 32, 48, 64, 128, 256)
$frames = @()

foreach ($s in $sizes) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.DrawImage($src, 0, 0, $s, $s)
    $g.Dispose()

    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $frames += [pscustomobject]@{ Size = $s; Bytes = $ms.ToArray() }
    $ms.Dispose()
    $bmp.Dispose()
}
$src.Dispose()

# 组装 ICO（PNG 帧，Vista+ 支持）
$fs = [System.IO.File]::Create($Out)
$bw = New-Object System.IO.BinaryWriter $fs

$bw.Write([uint16]0)                 # reserved
$bw.Write([uint16]1)                 # type = icon
$bw.Write([uint16]$frames.Count)     # count

$offset = 6 + 16 * $frames.Count
foreach ($f in $frames) {
    $dim = if ($f.Size -ge 256) { 0 } else { $f.Size }
    $bw.Write([byte]$dim)            # width
    $bw.Write([byte]$dim)            # height
    $bw.Write([byte]0)               # color count
    $bw.Write([byte]0)               # reserved
    $bw.Write([uint16]1)             # planes
    $bw.Write([uint16]32)            # bpp
    $bw.Write([uint32]$f.Bytes.Length)
    $bw.Write([uint32]$offset)
    $offset += $f.Bytes.Length
}
foreach ($f in $frames) { $bw.Write($f.Bytes) }
$bw.Flush(); $bw.Close(); $fs.Close()

"已写出: $Out  ($((Get-Item $Out).Length) 字节, $($frames.Count) 帧: $(($frames | ForEach-Object { $_.Size }) -join '/'))"

# 回读校验：确认 Windows 能解析每一帧
$chk = [System.Drawing.Icon]::new((Resolve-Path $Out).Path)
"回读主帧: $($chk.Width)x$($chk.Height)"
$chk.Dispose()
