# 战双帕弥什 PC · 官服 / B 服 换服器

在两服之间秒切，不用每次跑「修复游戏」。

---

## 它解决什么

战双 PC 端两个服共用一个游戏目录。游戏本体（`PGR.exe`、`GameAssembly.dll`、贴图模型、剧情资源）完全相同，差异只在渠道 SDK 的一小撮文件里。

现在换服的唯一办法是在对应启动器里点「修复游戏」，把渠道 SDK 覆盖回去，每次要等几分钟。

这个工具把那套差异文件两套都留一份，换服时直接覆盖，约 1 秒。

## 原理（实测依据）

渠道身份由这个文件决定：

```
Punishing Gray Raven Game\PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json
```

| 字段 | 官方服 | B 服 |
|---|---|---|
| `KR_PackageName` | `com.kurogame.haru.hero` | `com.kurogame.haru.bilibili` |
| `KR_ProductId` | `A1393` | `A1508` |
| `KR_ChannelId` | `19` | `46` |

两服登录方式也不同，这决定了 B 服必须走启动器：

- **官方服**：游戏内 Kuro 手机号登录，账号缓存写在 `%APPDATA%\KR_G148\A1393\`
- **B 服**：启动器做 B 站 OAuth，把 `oauthCode` 写进 `%APPDATA%\KR_G148\A1508\KRSDKUserLauncherCache.json`，游戏启动时读它

> 实测结论：只改 `KRSDKConfig.json`，游戏日志会正确读到 `ChannelId 46 / PkgId A1508`，但启动器不会写入 `oauthCode`，游戏仍会退回到 Kuro 手机号登录。所以**渠道 SDK 二进制必须一起换**，这也是「修复游戏」真正做的事。

## 怎么用

### 分发形态

`dist\PGR-Switcher-1.0.0-portable.zip` 是给人下载的便携包，解压即用，不需要装 PowerShell 模块、不需要运行时。
里面是 `PGR-Switcher.exe`（单文件，内嵌脚本）、`app.ico`、`使用说明.txt`。

exe 是 `build\Build-Exe.ps1` 用 ps2exe 打出来的，可复现：

```powershell
powershell -ExecutionPolicy Bypass -File build\Build-Exe.ps1
```

### 首次：准备 + 采集两套文件（一次性）

1. 双击 `PGR-Switcher.exe`，先弹出「使用前准备」：确认磁盘上至少有一份游戏本体、装好两个启动器（窗口里有下载按钮），工具会自动扫描路径
2. 当前在哪个服，就先点那个卡片下方的「重新采集」——当场采集，几秒
3. 另一个服：点它的「重新采集」，工具会打开对应启动器，你**在启动器里点「修复游戏」**，然后就不用管了。工具会盯着文件变化，修复一完成自动采集并提示

之后两边都显示「已就绪」。

### 日常：换服

双击 `PGR-Switcher.exe` → 点「切到 B 服并启动」或「切到官方服并启动」。首次之后不再弹准备窗口，需要时点右上角「使用说明」再看。

工具做的事：备份当前文件 → 覆盖目标渠道文件 → 逐个校验 SHA256 → 拉起对应启动器。

还会顺手解决一个小问题：游戏设置（画质、键位）在两个服是**分开存**的（`战双帕弥什` 与 `战双帕弥什(先锋测试)` 两个注册表键），互不影响。

### 游戏更新后

版本号变了，两套档案都要重采，否则工具会拒绝切换并提示「版本不符，请重新采集」。流程同「首次」。

> 这是这个方案唯一无法自动化的代价：每次大版本更新后，需要各服跑一次「修复游戏」。日常换服不再需要。

## 安全

- 每次切换前，被覆盖的文件会先整份备份到 `_backup\<时间戳>\`，内含 `_manifest.json` 记录原哈希
- 覆盖用「写临时文件 → 原子替换」，中途断电不会留下半个 DLL
- 覆盖后逐个文件比对 SHA256，对不上立即报错并告知备份位置

## 文件说明

| 路径 | 作用 |
|---|---|
| `PGR-Switcher.exe` | 双击入口（便携包里的单文件程序） |
| PGRSwitcher.ps1 | 全部逻辑与界面（PowerShell 5.1 兼容）
| uild\Build-Exe.ps1 | 打包脚本 |
| pp.ico | 程序图标 |
| 使用说明.txt | 给最终用户的快速上手 |
| `%LOCALAPPDATA%\PGRSwitcher\profiles\<渠道>\` | 采集下来的渠道差异文件（按机器保存，换 exe 不丢） |
| `profiles\<渠道>.json` | 采集元数据（版本、时间、每文件哈希） |
| `%LOCALAPPDATA%\PGRSwitcher\_backup\<时间戳>\` | 切换前的原文件备份，只保留最近 8 份 |
| `%LOCALAPPDATA%\PGRSwitcher\config.json` | 探测到的路径与引导状态 |
| `%LOCALAPPDATA%\PGRSwitcher\switcher.log` | 操作日志 |
| `_probe\` | 开发期验证脚本（离屏渲染界面、沙箱切换测试） |

## 自动探测的路径

- 游戏目录：从 `HKCU\Software\kurogame\KRLauncher\Haru_G148_default_10011\SingleLauncherInstallPath` 推
- B 服启动器：同上目录下的 `launcher.exe`
- 官服启动器：在 `C:\Games` / `D:\Games` / `E:\Games` 下找 `*Kuro*Launcher*\launcher.exe`

探测不对就在 `config.json` 里填死：

```json
{
  "GameDir": "D:\\Games\\Punishing Gray Raven bilibili\\Punishing Gray Raven Game",
  "LauncherB": "D:\\Games\\Punishing Gray Raven bilibili\\launcher.exe",
  "LauncherO": "D:\\Games\\KuroGames Launcher\\launcher.exe"
}
```

## 已知限制

- 采集清单默认 7 个文件（约 16 MB）。`KRSDKWebView` / `KRSDKWebViewOSR` 是完整的 Chromium 运行时（约 500 MB），两服同名同尺寸，判定为渠道无关，默认不采集。若某次换服后仍不对，可在代码里把 `-Full` 打开做完整采集
- 换服后需要你自己在启动器里点「进入游戏」，工具不会替你点
- B 服首次登录仍需在启动器里完成 B 站扫码

## 数据放在哪里

`profiles\`、`_backup\`、`config.json`、`switcher.log` 全部放在 **`%LOCALAPPDATA%\PGRSwitcher\`**，
不放在程序目录。

原因：这些数据描述的是「这台机器上装的那份游戏」，属于机器级状态；
而 exe 是可以被替换、被挪动的程序资产。早期版本把两者放一起，
导致换一个版本解压到新文件夹后档案"消失"，用户得再跑一遍「修复游戏」。

升级兼容：如果程序目录里存在旧版的 `profiles\`，首次运行会自动搬到数据目录，
确认搬迁完整后清理旧文件。

调试时可用环境变量 `PGRSW_DATA` 覆盖数据目录（测试脚本就是这么隔离的）。