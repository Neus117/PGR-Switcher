# 界面离屏渲染验证：不显示任何窗口，按内容自然高度渲染成 PNG
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = Join-Path $repoRoot 'PGRSwitcher.ps1'
. $tool -LoadOnly

$window = Build-Ui

# 灌入真实会显示的文案
$window.FindName('TxtCurrent').Text        = '当前：官方服'
$window.FindName('TxtVersion').Text        = 'v4.9.1'
$window.FindName('TxtStateOfficial').Text  = '已就绪 · 采集于 2026-12-13 15:05:23'
$window.FindName('TxtStateBilibili').Text  = '尚未采集 · 需要先在启动器里修复一次'
$window.FindName('TxtStatus').Text         = '已切换到 B 服。请在启动器里点「进入游戏」。备份：20261213_150603_539'

$w = 760
$content = $window.Content
$content.Measure((New-Object System.Windows.Size($w, [double]::PositiveInfinity)))
$h = [int][Math]::Ceiling($content.DesiredSize.Height)
"内容自然高度: $h"

$content.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$content.UpdateLayout()

$wrap = New-Object System.Windows.Controls.Border
$wrap.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#0E1015'))
$window.Content = $null
$wrap.Child = $content
$wrap.Measure((New-Object System.Windows.Size($w, $h)))
$wrap.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$wrap.UpdateLayout()

$rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32))
$rtb.Render($wrap)

$enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
$out = Join-Path $PSScriptRoot 'shots\ui_offscreen.png'
New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
$fs = [System.IO.File]::Open($out, [System.IO.FileMode]::Create)
$enc.Save($fs)
$fs.Close()

"渲染完成: $out  尺寸: $($rtb.PixelWidth)x$($rtb.PixelHeight)"
