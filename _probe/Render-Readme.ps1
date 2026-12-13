# 离屏渲染 README 用的界面截图（两服都已就绪的状态），不弹窗
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = Join-Path $repoRoot 'PGRSwitcher.ps1'
. $tool -LoadOnly

$w0 = Build-Ui
$w0.FindName('TxtCurrent').Text       = '当前：官方服'
$w0.FindName('TxtVersion').Text       = 'v4.9.1'
$w0.FindName('TxtStateOfficial').Text = '已就绪 · 采集于 2026-12-13 15:15:11'
$w0.FindName('TxtStateBilibili').Text = '已就绪 · 采集于 2026-12-13 15:20:36'
$w0.FindName('TxtStatus').Text        = '就绪'

$w = 760
$content = $w0.Content
$content.Measure((New-Object System.Windows.Size($w, [double]::PositiveInfinity)))
$h = [int][Math]::Ceiling($content.DesiredSize.Height)
$content.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$content.UpdateLayout()

$wrap = New-Object System.Windows.Controls.Border
$wrap.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#0E1015'))
$w0.Content = $null
$wrap.Child = $content
$wrap.Measure((New-Object System.Windows.Size($w, $h)))
$wrap.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$wrap.UpdateLayout()

# 2 倍像素密度，README 里看清
$dw = $w * 2
$dh = $h * 2
$rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($dw, $dh, 192, 192, ([System.Windows.Media.PixelFormats]::Pbgra32))
$rtb.Render($wrap)

$enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
$out = Join-Path $repoRoot 'docs\images\界面.png'
New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
$fs = [System.IO.File]::Open($out, [System.IO.FileMode]::Create)
$enc.Save($fs)
$fs.Close()
"渲染完成: $out  $($rtb.PixelWidth)x$($rtb.PixelHeight)"
