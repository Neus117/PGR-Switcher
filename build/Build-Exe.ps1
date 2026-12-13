# 构建单文件 exe（用 Windows PowerShell 5.1 打包，保证在只有 5.1 的机器上也能跑）
$ErrorActionPreference = 'Stop'

$root    = Split-Path -Parent $PSScriptRoot
$input   = Join-Path $root 'PGRSwitcher.ps1'
$output  = Join-Path $root 'PGR-Switcher.exe'
$icon    = Join-Path $root 'app.ico'

if (-not (Test-Path $input)) { throw "missing input: $input" }
if (-not (Test-Path $icon)) { throw "missing icon: $icon" }
if (Test-Path $output) { Remove-Item $output -Force }

# ps2exe：优先用已安装的模块
$mod = Get-Module -ListAvailable ps2exe | Select-Object -First 1
if (-not $mod) {
    $guess = Join-Path $env:USERPROFILE 'Documents\PowerShell\Modules\ps2exe'
    if (Test-Path $guess) {
        $psd1 = Get-ChildItem $guess -Recurse -Filter 'ps2exe.psd1' | Sort-Object FullName -Descending | Select-Object -First 1
        if ($psd1) { $mod = $psd1 }
    }
}
if (-not $mod) { throw 'ps2exe 未安装：Install-Module ps2exe -Scope CurrentUser' }
$modPath = $mod.Path
if (-not $modPath) { $modPath = $mod.FullName }
Import-Module $modPath -Force

# 标题用码点拼，避免命令行/文件编码影响
$title = [string]::Join('', @(
        [char]0x6218, [char]0x53CC, [char]0x5E15, [char]0x5F25, [char]0x4EC0,
        ' ', [char]0x00B7, ' ', [char]0x6362, [char]0x670D, [char]0x5668
    ))

Invoke-PS2EXE -inputFile $input `
    -outputFile $output `
    -iconFile $icon `
    -STA -noConsole -x64 -DPIAware `
    -title $title `
    -description 'Switch between official and bilibili servers for Punishing Gray Raven PC' `
    -product 'PGR Switcher' `
    -company 'Neus117' `
    -version '1.0.0.0' `
    -copyright 'MIT'

if (-not (Test-Path $output)) { throw 'build produced no exe' }

$fi = Get-Item $output
"BUILT: $($fi.FullName)"
"SIZE : {0:N0} bytes ({1:N2} MB)" -f $fi.Length, ($fi.Length / 1MB)
"SHA256: $((Get-FileHash $output -Algorithm SHA256).Hash)"
