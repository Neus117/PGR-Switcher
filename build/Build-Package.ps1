# 打便携包：先把 exe 构建出来，再把运行必需的文件和许可一起压进 zip
# 用法：powershell -ExecutionPolicy Bypass -File build\Build-Package.ps1
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$dist     = Join-Path $repoRoot 'dist'
$version  = '1.0.0'
$zipPath  = Join-Path $dist "PGR-Switcher-$version-portable.zip"

# 1) 构建 exe（内部已含语法与变量名门禁）
& (Join-Path $PSScriptRoot 'Build-Exe.ps1')

# 2) 暂存
$stage = Join-Path $env:TEMP "pgr_pkg_stage_$PID"
if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

$payload = @(
    @{ Src = (Join-Path $repoRoot 'PGR-Switcher.exe'); Name = 'PGR-Switcher.exe' },
    @{ Src = (Join-Path $repoRoot 'app.ico');          Name = 'app.ico' },
    @{ Src = (Join-Path $repoRoot '使用说明.txt');      Name = '使用说明.txt' },
    # MIT 要求副本附带许可声明，便携包里必须有
    @{ Src = (Join-Path $repoRoot 'LICENSE');          Name = 'LICENSE' }
)
foreach ($item in $payload) {
    if (-not (Test-Path -LiteralPath $item.Src)) { throw "缺少打包文件: $($item.Src)" }
    Copy-Item -LiteralPath $item.Src -Destination (Join-Path $stage $item.Name) -Force
}

# 3) 压缩
if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Path $dist -Force | Out-Null }
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zipPath -CompressionLevel Optimal

# 4) 报告
"包内文件:"
Get-ChildItem -LiteralPath $stage | ForEach-Object { "  {0,8}  {1}" -f $_.Length, $_.Name }
$fi = Get-Item -LiteralPath $zipPath
""
"PACKAGE: $($fi.FullName)"
"SIZE   : {0:N0} bytes" -f $fi.Length
"SHA256 : $((Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash)"

Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
