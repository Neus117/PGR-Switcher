# 沙箱验证：不触碰真实游戏目录，验证 采集 / 切换 / 校验 / 备份 全链路
$ErrorActionPreference = 'Stop'

$tool  = 'D:\Coding\MyGitHub\PGR-Switcher\PGRSwitcher.ps1'
$real  = 'D:\Games\Punishing Gray Raven bilibili\Punishing Gray Raven Game'
$sand  = Join-Path $env:TEMP 'pgr_switch_sandbox\Punishing Gray Raven Game'

if (Test-Path (Join-Path $env:TEMP 'pgr_switch_sandbox')) {
    Remove-Item (Join-Path $env:TEMP 'pgr_switch_sandbox') -Recurse -Force
}
New-Item -ItemType Directory -Path $sand -Force | Out-Null

# 1) 用真实文件搭一个同结构的沙箱游戏目录
$core = @(
    'PGR_Data\Plugins\KRSDKEx.dll'
    'PGR_Data\Plugins\KRSDKExternal.exe'
    'PGR_Data\Plugins\KRShmq.dll'
    'PGR_Data\Plugins\kurodata.dll'
    'PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json'
    'PGR_Data\Plugins\KRSDKRes\KRSDKWebView\KRShmq.dll'
    'LocalGameResources.json'
)
foreach ($rel in $core) {
    $src = Join-Path $real $rel
    $dst = Join-Path $sand $rel
    $d = Split-Path -Parent $dst
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    Copy-Item -LiteralPath $src -Destination $dst -Force
}
Copy-Item -LiteralPath (Join-Path $real 'PGR.exe') -Destination (Join-Path $sand 'PGR.exe') -Force

# 2) 加载工具函数（不启界面）
. $tool -LoadOnly

Write-Output '===== 沙箱初始状态 ====='
"GameDir 参数: $sand"
"检测渠道   : $(Get-CurrentChannel -GameDir $sand)"
"检测版本   : $(Get-GameVersion -GameDir $sand)"
"含 PGR.exe : $(Test-Path (Join-Path $sand 'PGR.exe'))"

# 3) 采集「官方服」档
$meta = Invoke-Capture -GameDir $sand -Channel 'official'
Write-Output "`n===== 采集 official ====="
"文件数: $($meta.Files.Count)  版本: $($meta.GameVersion)"
$meta.Files | ForEach-Object { "  {0,10}  {1}  {2}" -f $_.Size, $_.Sha256.Substring(0,12), $_.Rel }

# 4) 造一个「B 服」档：把配置改成 B 服身份，只改配置（足以验证切换机制）
$biliDir = Join-Path $script:ProfileDir 'bilibili'
if (Test-Path $biliDir) { Remove-Item $biliDir -Recurse -Force }
New-Item -ItemType Directory -Path $biliDir -Force | Out-Null
foreach ($f in $meta.Files) {
    $dst = Join-Path $biliDir $f.Rel
    $d = Split-Path -Parent $dst
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    Copy-Item -LiteralPath (Join-Path $sand $f.Rel) -Destination $dst -Force
}
$cfgInProfile = Join-Path $biliDir 'PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json'
$txt = [System.IO.File]::ReadAllText($cfgInProfile, [System.Text.Encoding]::UTF8)
$txt = $txt.Replace('com.kurogame.haru.hero', 'com.kurogame.haru.bilibili')
$txt = $txt.Replace('"KR_ProductId" : "A1393"', '"KR_ProductId" : "A1508"')
$txt = $txt.Replace('"KR_ChannelId" : "19"', '"KR_ChannelId" : "46"')
[System.IO.File]::WriteAllText($cfgInProfile, $txt, (New-Object System.Text.UTF8Encoding($false)))

# 重写 bilibili 档的元数据（哈希要跟改过的配置一致）
$records = @()
foreach ($f in $meta.Files) {
    $p = Join-Path $biliDir $f.Rel
    $records += [pscustomobject]@{
        Rel    = $f.Rel
        Size   = (Get-Item -LiteralPath $p).Length
        Sha256 = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
    }
}
$bm = [pscustomobject]@{
    Channel = 'bilibili'; Package = 'com.kurogame.haru.bilibili'; ProductId = 'A1508'
    GameVersion = $meta.GameVersion; CapturedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Full = $false; Files = $records
}
[System.IO.File]::WriteAllText((Join-Path $script:ProfileDir 'bilibili.json'),
    ($bm | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

Write-Output "`n===== 两个档就绪状态 ====="
"official ready: $(Test-ProfileReady -Channel 'official')"
"bilibili ready: $(Test-ProfileReady -Channel 'bilibili')"

# 5) 切到 B 服
Write-Output "`n===== 切换到 bilibili ====="
$backup = Invoke-Switch -GameDir $sand -Target 'bilibili'
"切换后渠道: $(Get-CurrentChannel -GameDir $sand)"
"备份目录  : $backup"
"备份文件  : $((Get-ChildItem $backup -Recurse -File | Measure-Object).Count) 个"
"备份含清单: $(Test-Path (Join-Path $backup '_manifest.json'))"

# 6) 切回官方服
Write-Output "`n===== 切回 official ====="
$backup2 = Invoke-Switch -GameDir $sand -Target 'official'
"切换后渠道: $(Get-CurrentChannel -GameDir $sand)"
"备份目录  : $backup2"

# 7) 反向验证：故意破坏一个文件，切换必须报错
Write-Output "`n===== 破坏后校验是否生效 ====="
$cfg = Join-Path $sand 'PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json'
$orig = [System.IO.File]::ReadAllText($cfg, [System.Text.Encoding]::UTF8)
[System.IO.File]::WriteAllText($cfg, $orig.Replace('"KR_ChannelId" : "19"', '"KR_ChannelId" : "99"'),
    (New-Object System.Text.UTF8Encoding($false)))
$threw = $false
try { $null = Invoke-Switch -GameDir $sand -Target 'bilibili' } catch { $threw = $true; "已按预期抛错: $($_.Exception.Message)" }
"异常被抛出: $threw"

# 8) 版本不匹配必须拒绝
Write-Output "`n===== 版本不符是否拒绝 ====="
$bmetaPath = Join-Path $script:ProfileDir 'bilibili.json'
$bmetaTxt = [System.IO.File]::ReadAllText($bmetaPath, [System.Text.Encoding]::UTF8)
$bmetaObj = $bmetaTxt | ConvertFrom-Json
$bmetaObj.GameVersion = '4.8.0'
[System.IO.File]::WriteAllText($bmetaPath, ($bmetaObj | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
$threw2 = $false
try { $null = Invoke-Switch -GameDir $sand -Target 'bilibili' } catch { $threw2 = $true; "已按预期拒绝: $($_.Exception.Message)" }
"版本守卫生效: $threw2"

Write-Output "`n===== 结束 ====="
