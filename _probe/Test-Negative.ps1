# 负向验证：篡改档案里记录的哈希，切换必须在写完后校验并报错回滚提示
$ErrorActionPreference = 'Stop'
$tool = 'D:\Coding\MyGitHub\PGR-Switcher\PGRSwitcher.ps1'
$sand = Join-Path $env:TEMP 'pgr_switch_sandbox\Punishing Gray Raven Game'

. $tool -LoadOnly

Write-Output "沙箱当前渠道: $(Get-CurrentChannel -GameDir $sand)"

# 1) 篡改 bilibili 档案里某个文件的记录哈希
$metaPath = Join-Path $script:ProfileDir 'bilibili.json'
$meta = [System.IO.File]::ReadAllText($metaPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
$meta.GameVersion = (Get-GameVersion -GameDir $sand)   # 先把版本守卫排除掉
$meta.Files[0].Sha256 = ('0' * 64)
[System.IO.File]::WriteAllText($metaPath, ($meta | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

$threw = $false
try { $null = Invoke-Switch -GameDir $sand -Target 'bilibili' }
catch { $threw = $true; "已按预期抛错: $($_.Exception.Message)" }
"哈希校验生效: $threw"

# 2) 备份目录唯一性：连续两次切换必须是两个不同目录
$meta2 = [System.IO.File]::ReadAllText($metaPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
$meta2.Files[0].Sha256 = (Get-FileHash (Join-Path (Join-Path $script:ProfileDir 'bilibili') $meta2.Files[0].Rel) -Algorithm SHA256).Hash
[System.IO.File]::WriteAllText($metaPath, ($meta2 | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

$b1 = Invoke-Switch -GameDir $sand -Target 'bilibili'
$b2 = Invoke-Switch -GameDir $sand -Target 'official'
"备份1: $b1"
"备份2: $b2"
"两次备份目录不同: $($b1 -ne $b2)"
"备份1 文件数: $((Get-ChildItem $b1 -Recurse -File | Measure-Object).Count)"
"备份2 文件数: $((Get-ChildItem $b2 -Recurse -File | Measure-Object).Count)"

Write-Output "`n最终沙箱渠道: $(Get-CurrentChannel -GameDir $sand)"
