# 验证「重新采集官方服」按钮全链路（当前就在官服，不会打开任何窗口）
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = 'D:\Coding\MyGitHub\PGR-Switcher\PGRSwitcher.ps1'
. $tool -LoadOnly

function Show-ErrorBox {
    param([string]$Message, [string]$Title = '')
    Write-Host "[ERRBOX] $Title :: $Message"
}

$w = Start-Ui -NoShow
"点击前状态栏: $($w.FindName('TxtStatus').Text)"
"点击前 B服文案: $($w.FindName('TxtStateBilibili').Text)"

$btn = $w.FindName('BtnRecapOfficial')
"按钮: $($btn.Name)  Content=$($btn.Content)  Tag=$($btn.Tag)"

try {
    $btn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    '点击已触发'
}
catch {
    "点击抛出异常: $($_.Exception.Message)"
    $_.ScriptStackTrace
}

Start-Sleep -Milliseconds 500
Write-Output "`n===== 点击后 ====="
"状态栏     : $($w.FindName('TxtStatus').Text)"
"官服文案   : $($w.FindName('TxtStateOfficial').Text)"
"按钮可用性 : Official=$($w.FindName('BtnOfficial').IsEnabled) Bilibili=$($w.FindName('BtnBilibili').IsEnabled)"
