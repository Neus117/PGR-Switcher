# 构建单文件 exe（用 Windows PowerShell 5.1 打包，保证在只有 5.1 的机器上也能跑）
$ErrorActionPreference = 'Stop'

$root    = Split-Path -Parent $PSScriptRoot
$input   = Join-Path $root 'PGRSwitcher.ps1'
$output  = Join-Path $root 'PGR-Switcher.exe'
$icon    = Join-Path $root 'app.ico'

if (-not (Test-Path $input)) { throw "missing input: $input" }
if (-not (Test-Path $icon)) { throw "missing icon: $icon" }

# 门禁：PowerShell 允许中文进变量名，"$label启动器" 会被当成一个变量而崩。
# 中文字面量必须写成 ${label}启动器。
$bad = Select-String -Path $input -Pattern '\$[A-Za-z_][A-Za-z0-9_]*[\u4e00-\u9fff]' -AllMatches
if ($bad) {
    $detail = ($bad | ForEach-Object {
            foreach ($m in $_.Matches) { "  行 $($_.LineNumber): $($m.Value)" }
        }) -join [Environment]::NewLine
    throw ("发现「变量名后紧跟中文」的写法，运行时会报『检索不到变量』：`n$detail`n" +
           "改用花括号：`${name}中文")
}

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
