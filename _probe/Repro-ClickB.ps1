# 复现「切到 B 服」点击报错：不显示窗口，直接触发 Click 事件，弹窗改成打印
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = 'D:\Coding\MyGitHub\PGR-Switcher\PGRSwitcher.ps1'
. $tool -LoadOnly

# 静音弹窗（脚本级函数，覆盖后可拦截）
function Show-ErrorBox {
    param([string]$Message, [string]$Title = '')
    Write-Host "[ERRBOX] $Title :: $Message"
}

Write-Output '===== 前置状态 ====='
"B服档案就绪: $(Test-ProfileReady -Channel 'bilibili')"
"当前渠道    : $(Get-CurrentChannel -GameDir (Get-Settings).GameDir)"

$w = Start-Ui -NoShow
Write-Output "`n窗口已建，开始模拟点击 B 服按钮"

$btn = $w.FindName('BtnBilibili')
"按钮: $($btn.Name)  Content=$($btn.Content)"

try {
    $btn.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    Write-Output '点击已触发'
}
catch {
    Write-Output '===== 点击抛出异常 ====='
    "Message: $($_.Exception.Message)"
    "Type   : $($_.Exception.GetType().FullName)"
    "Stack  :"
    $_.ScriptStackTrace
}

Start-Sleep -Milliseconds 300
Write-Output "`n===== 点击后界面文案 ====="
"状态栏: $($w.FindName('TxtStatus').Text)"
