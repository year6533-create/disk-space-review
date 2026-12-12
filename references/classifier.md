# 分类知识库：路径 → 是什么 → 能不能删 → 置信度

来源：`krezio/roomy` main 分支 `Scanner.cs` / `Models.cs` / `LeftoverFinder.cs` / `CacheFinder.cs`，
已用 REA 对本机 `0.1.8.0`（`Roomy.dll`，SHA-256 `02f00437…e44822fc`）核对枚举、动作与 P/Invoke 一致。

**读表须知**

- `Env.Local` = `%LOCALAPPDATA%`，`Env.Roaming` = `%APPDATA%`，`Env.ProgramData` = `%PROGRAMDATA%`，
  `Env.Windows` = `%SystemRoot%`，`Env.Temp` = `Path.GetTempPath()`，`Env.Downloads` = 已知目录
  GUID `{374DE290-123F-4565-9164-39C4925E467B}`（**二进制实证存在于 `Roomy.Core.Native..cctor`**，
  故跟随重命名与重定向，而非写死字符串）。
- 「档位」列用对用户口径的四分法；括号内是代码真值（`Safety` 只有 `Safe` / `Review` 两值）。
- 「默选」= 是否自动进入待清理清单。凡 `Check first` 一律 false。
- **`%PROGRAMDATA%` 的归属**：它既是 `shaders`（§4 的 `ProgramData\NVIDIA Corporation\NV_Cache`，
  `Scanner.cs:238`）与 `windows`（§6 的 `ProgramData\...\WER`，`Scanner.cs:269`）的父根，
  又是系统级数据容器。`guard.ps1` 因此把**本体**列为 Tier A（不可整体抹除）、把高危子路径
  `ProgramData\Package Cache` **具名**列为 Tier B。若整棵 ProgramData 子树封死，上表两类条目会永远无法执行。
- **agent 沙箱会重写 `$env:TEMP`**：本机实测它是 `%LOCALAPPDATA%\Temp\dsh-XXXX` 这类每命令随机目录，
  用它当"用户临时目录"会测出接近 0 的结果、导致 `temp` 类整类漏报。脚本一律显式取 `%LOCALAPPDATA%\Temp`。

---

## 一、上游 13 类（有代码依据）

### 1. `temp` — 临时文件 ｜ Safe ｜ 默选 ✅ ｜ MinAge **1 天**
- `Env.Temp` （`Scanner.cs:144`）
- **是什么**：应用工作时产生却忘记清理的残留。
- **删了会怎样**：正在使用的文件被占用跳过；**只清超过一天的**，避免打断进行中的安装或解压。

### 2. `browser` — 浏览器缓存 ｜ Safe ｜ 默选 ✅
只取缓存子目录，**代码里根本不出现** `Cookies` / `Login Data` / `History` / `Bookmarks`，
因此登录态、密码、历史天然不会被碰（白名单机制，非黑名单排除）。

- Chromium 系（`Scanner.cs:148-173`），每根取：`ShaderCache`、`GrShaderCache`、`GraphiteDownCache`*
  + 仅对 `Default` / `Guest Profile` / `Profile *` 三种 profile 取 `Cache`、`Code Cache`、`GPUCache`
  | 浏览器 | 根 |
  |---|---|
  | Chrome | `Env.Local\Google\Chrome\User Data` |
  | Edge | `Env.Local\Microsoft\Edge\User Data` |
  | Brave | `Env.Local\BraveSoftware\Brave-Browser\User Data` |
  | Vivaldi | `Env.Local\Vivaldi\User Data` |
  | Chromium | `Env.Local\Chromium\User Data` |
  （* 原文为 `GraphiteDawnCache`）
- Firefox：`Env.Local\Mozilla\Firefox\Profiles\<每个>\cache2` —— `prefs.js` / `places.sqlite` 不在集合内
- Opera：`Env.Local\Opera Software\{Opera Stable, Opera GX Stable}\Cache`
- **删了会怎样**：登录状态不受影响；部分网站首次打开可能略慢。

### 3. `apps` — 应用缓存 ｜ Safe ｜ 默选 ✅
位模式 `Bits(root)` = `Cache` / `Code Cache` / `GPUCache`（`Scanner.cs:192`）

| 目标 | 路径 |
|---|---|
| Discord | `Env.Roaming\{discord,discordptb,discordcanary}\` × `Bits` |
| Slack | `Env.Roaming\Slack\` × `Bits` |
| Teams 经典 | `Env.Roaming\Microsoft\Teams\` × `Bits` |
| 新 Teams | `Env.Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\{Default,WV2Profile*}\` × `Bits` |
| Spotify | `Env.Local\Spotify\Browser\` × `Bits` ＋ `Env.Local\Spotify\Data` ＋ `Env.Local\Packages\SpotifyAB.SpotifyMusic_zpdnekdrzrea0\LocalCache\Spotify\Data` |
| Epic | `Env.Local\EpicGamesLauncher\Saved\webcache*` |
| VS Code | `Env.Roaming\Code\` × `Bits` ＋ `CachedData` ＋ `CachedExtensionVSIXs` |
| Steam 内置浏览器 | `Env.Local\Steam\htmlcache` |
| Battle.net / EA / Ubisoft / Riot / GOG | 见下方「布局识别」 |
| npm | `Env.Local\npm-cache\_cacache` |
| pip | `Env.Local\pip\Cache` |
| Yarn | `Env.Local\Yarn\Cache` |
| NuGet | `Env.Local\NuGet\v3-cache` |

**布局识别（本库最可移植的一条规则）**：游戏启动器内嵌 CEF，**不靠目录名**判断。
`CacheFinder.cs:19-29`：递归 **≤6 层**、跳过 reparse，命中 `Cache`/`Code Cache`/`GPUCache` 还需满足
—— 其父目录同时存在 `Code Cache` 或 `GPUCache`，**或**该 `Cache` 内有 `Cache_Data` 子目录。
理由（代码注释原意）：避免把"应用自己起的名为 cache 的数据"当缓存删掉。测试反向钉死此规则。

- Spotify 特别豁免：**离线下载 `Storage` 永不碰**（代码注释 "Offline downloads (Storage) are left alone"）
- 各启动器：**只清缓存目录，绝不碰登录态与游戏数据**（注释原话）

### 4. `shaders` — GPU 着色器缓存 ｜ Safe ｜ 默选 **❌**（全库唯一的"安全但不预选"）
`D3DSCache`、`NVIDIA\{DXCache,GLCache}`、`NVIDIA Corporation\NV_Cache`（Local 与 ProgramData 两处）、
`AMD\{DxCache,DxcCache,GLCache,VkCache}`、`Intel\ShaderCache`、每个 Steam 库的 `steamapps\shadercache`。
- **删了会怎样**：游戏会自动重建，只是下次启动初期可能稍有卡顿。→ 因需重新编译，故**不替你预选**。

### 5. `crash` — 崩溃报告 ｜ Safe ｜ 默选 ✅
`Env.Local\CrashDumps`、`Env.Local\Microsoft\Windows\WER`
- **是什么**：应用崩溃时 Windows 保存的报告，只有开发者用得上。

### 6. `windows` — 系统更新残留 ｜ ⚠️ **本 skill 降级为 Check first** ｜ 需管理员
上游为 `Safe`+默选+**不弹确认**（`Scanner.cs:264-269`），且除 `Windows\Temp` 外**无 minAge**。
`%SystemRoot%\SoftwareDistribution\Download`、`…\ServiceProfiles\NetworkService\…\DeliveryOptimization\Cache`、
`%SystemRoot%\Temp`(1 天)、`%SystemRoot%\Minidump`、`%SystemRoot%\MEMORY.DMP`、
`Env.ProgramData\Microsoft\Windows\WER\{ReportArchive,ReportQueue}`
- **为何降级**：`MEMORY.DMP` 可能是用户当下唯一能查蓝屏原因的证据；`WinSxS` 更不在列（见 Keep 区）。
- **不提权时**：整块标 Blocked、不测量、不列条目，**汇总数字不掺假**（照抄上游 `Scanner.cs:258-262`）。

### 7. `installers` — 旧安装包 ｜ Check first（`Review`）｜ MinAge **7 天**
仅 **Downloads 根层的散文件**，扩展名 `.exe/.msi/.msix/.msixbundle/.appx/.appxbundle`。
判定用**目录名精确相等**（`Scanner.cs:281-284`）—— 解压文件夹里的 `.exe` 多是便携应用，**不碰**。
- 时间基准：`max(CreationTime, LastWriteTime)`（`Scanner.cs:124`）

### 8. `downloads` — 大而久未动的下载 ｜ Check first（`Review`）｜ ≥**250 MiB** 且 ≥**30 天**
排除安装包扩展名以免与上一类重复；时间取 `max(创建, 修改, 最后访问)`。
- ⚠️ `LastAccessTime` 在禁用最后访问时间更新的卷上不可靠 —— **报数时要注明这是启发式**。
- 本类可送回收站（默认即回收站），因为它删的是用户文件而非缓存。

### 9. `games` — 久未游玩的 Steam 游戏 ｜ Check first ｜ **不删除，只交还**
- 定位：HKCU `Software\Valve\Steam` → `SteamPath`，回退 `Program Files (x86)\Steam`；
  多库解析 `<root>\steamapps\libraryfolders.vdf`
- 读 `appmanifest_*.acf` 取 `appid/name/installdir/SizeOnDisk/LastPlayed`；**体积用 Steam 自报值，不实测**
- 入选：≥1 GiB 且（60 天未玩 **或从未记录**）。注："Steam 只在首次启动后才写 LastPlayed，
  装了没开过的游戏是**没有这个键**，不是 0"（`Steam.cs:72-78`）
- 卸载一律 `steam://uninstall/{AppId}`，**绝不直接删 `common` 目录**（会留下"已安装"假象）
- 显式排除 AppId `228980`（VC 运行库集合）

### 10. `winold` — 旧 Windows ｜ Check first ｜ **不删除，只交还**
`C:\Windows.old` 只测体积；动作是打开 `ms-settings:storagesense`。
逐字路径话术：`设置 → 系统 → 存储 → 临时文件 → 以前的 Windows 安装文件`

### 11. `hibernation` — 休眠文件 ｜ Keep→需用户决定 ｜ **绝不直接删文件**
- 用 `powercfg /hibernate off`（`Verb="runas"`），**由 Windows 自己移除文件**；`Win32Exception` 视为用户拒绝
- 免管理员读体积：读目录项 `e.Length`，`AttributesToSkip = 0`（让系统/隐藏文件可见）
- **必说的代价**：快速启动会一并关闭；执行后复查 `!IsOn`，未生效不得报成功
- 体积锚点话术："大小与内存相当"

### 12. `leftovers` — 卸载残留 AppData ｜ Check first ｜ **永不预选**
`LeftoverFinder.cs` 六道闸门，顺序不可乱：
1. 名称以 `.` 或 `{` 开头 → 跳过（**点目录常存存档**，如 `.minecraft`）
2. 带 `ReparsePoint` 或 `System` 属性 → 跳过
3. 命中 `Never` 白名单 → 跳过（系统/驱动/包管理器/浏览器厂商/已在别处清理的应用，约 60 项）
4. **与"已安装"交叉验证**：HKLM 64 位、HKLM 32 位、HKCU `...\Uninstall` 的**键名 + DisplayName + Publisher
   + InstallLocation 末级目录**；`%LOCALAPPDATA%\Packages` 的 `Split('_')[0]`；
   `Program Files` / `(x86)` / `Env.Local\Programs` 一级目录名。归一化＝转小写只留字母数字；
   整名 ≥3 字符入集合，按 ` ._-(),` 拆词后 ≥4 字符单独入集合
5. **匹配方向偏向保留**：归一化后长度 <4 一律视为"属于已安装"；集合内**任意名字与目录名互为子串**即认为已装
6. 阈值：≥**50 MiB** 且**最近改动 ≥ 90 天前**（文案说"3 个月"，代码是 90 天，跨月边界不等价）
   - "最近改动" = 目录自身与**内部所有条目** `LastWriteTimeUtc` 的最大值，不是创建时间
- 扫描根仅 3 个且**只看第一层**：`Env.Local`、`Env.Roaming`、`Env.Local\..\LocalLow`
- 语义：`WholeFolder = true`（内容清完再移走目录本体）

### 13. `recycle` — 回收站 ｜ Safe ｜ 默选 ✅ ｜ 不走文件系统枚举
`SHQueryRecycleBin` 取体积/条目数，`SHEmptyRecycleBin` 清空，前后各查一次按**实测差值**记账。
- ⚠️ 路径占位符是 `shell:RecycleBinFolder`（shell 命名空间别名，**不是文件系统路径**）：
  必须按动作类型分派，**误送删除函数会在路径校验处静默失败**。
- ⚠️ **顺序不变量**：同一批里若既清空回收站又往里回收文件，**清空必须排在最前**，否则刚扔进去的被清掉。
- 必说："清空回收站后，空间才会真正释放。"

---

## 二、本 skill 补充区（上游没有，针对开发机/本机实测需要）

> 这些条目**不是逆向所得**，是依据同一套判据外推。标注为 `推断`，置信度低于第一区，
> 除能明确证明可再生者外，一律按 **Check first** 处理。

| 目标 | 路径 | 档位 | 依据 |
|---|---|---|---|
| Android **AVD 虚拟磁盘** | `%USERPROFILE%\AppData\Roaming\apkstart\runtime\avd\*.avd\*.qcow2` 等 | **Check first** | 用户数据（已装 App、账号），**属可再生性最弱的一类，绝不自动删** |
| Android SDK / 平台包 | `%LOCALAPPDATA%\Android\Sdk\{emulator,system-images,platforms,extras}` | Rebuilds itself（`sdkmanager` 可重下） | 但 `system-images` 体积大、重下慢 → 报数时提示 |
| adb 临时物 | `%LOCALAPPDATA%\Temp\adb*`、`%LOCALAPPDATA%\Android\.avdmanager` | Safe | 推断 |
| **WSL 发行版磁盘** | `...\lxss\Data\ext4.vhdx`、`%LOCALAPPDATA%\wsl\*` | **Keep → 交还** | 虚拟磁盘。**只识别、只说明归属，绝不删不压缩**；收缩交给 `wsl --shutdown` + `diskpart`/`wsl --manage` |
| **Docker 数据盘** | `%LOCALAPPDATA%\Docker\wsl\disk\docker_data.vhdx` | **Keep → 交还** | 同上；`Manage it in Docker` |
| Hyper-V 检查点 | `*.avhdx` | **Keep → 交还** | 归 Hyper-V 管理器 |
| pnpm 存储 | `%LOCALAPPDATA%\pnpm-store`、`%LOCALAPPDATA%\pnpm-cache` | Rebuilds itself | 与上游 npm/pip/Yarn/NuGet 同构 |
| conda 包缓存 | `%USERPROFILE%\.conda\pkgs`、`%LOCALAPPDATA%\conda\pkgs` | Rebuilds itself | 可重下；但**先 `conda clean --dry-run`** |
| Gradle / Maven / Cargo / Go | `%USERPROFILE%\.gradle\caches`、`\.m2\repository`、`\.cargo\registry`、`%LOCALAPPDATA%\.glint\cache`、`Go/pkg/mod` | **Check first** | 可再生但重建代价高（尤其 `.m2`、`.gradle` 触发全量重下），**不预选** |
| 各类 `.cache` 目录 | `%USERPROFILE%\.cache`、`%LOCALAPPDATA%\.nv` | Check first | 名称通用、内容混杂 → **典型"我不确定"案例，必须降级** |
| 浏览器代码缓存 | 已在 §2 覆盖；补充 `Code Cache` 之外的 `Service Worker\CacheStorage` | **Check first** | 上游不碰，含义不明 |
| `C:\Windows\WinSxS` | — | **Keep** | **只允许 DISM 官方路径**（`Dism /Online /Cleanup-Image /StartComponentCleanup`），**永不进删除清单** |
| `pagefile.sys` | `C:\pagefile.sys` | **Keep** | 交给 Windows 管理；内存充裕的机器动了没收益 |
| 崩溃/诊断转储（系统级） | `%SystemRoot%\MEMORY.DMP`、`Minidump` | **Check first** | 见 §6 |
| `Package Cache` | `%PROGRAMDATA%\Package Cache` | **Keep** | 上游 `LeftoverFinder.Never` 明确列了它（不当残留也不清）。MSI/MSP 缓存，删除影响已装软件的修复与卸载；且位于 ProgramData 内，已由 `guard.ps1` 具名列为 Tier B。**只报体积，交还「设置 → 系统 → 存储 → 临时文件」** |
| 包管理器缓存的**真实位置** | 由 `npm config get cache` / `pip cache dir` / `NPM_CONFIG_CACHE` / `PIP_CACHE_DIR` / `GRADLE_USER_HOME` / `CONDA_PKGS_DIRS` / `CARGO_HOME` 决定 | Rebuilds itself → 按 Check 处理 | 一台已配重定向的开发机实测：`npm config get cache` 指向非默认卷（缓存 691 MB），而按 `%LOCALAPPDATA%\npm-cache` 硬编码只测到 **976 字节**。**上游 krezio 同样是硬编码**，在这类机器上会整块漏报 |

**虚拟磁盘的通用规则**（补 `DiskLabel` 在本机的空缺）：识别 `*.vhdx / *.avhdx / *.vhd / *.qcow2` 时，
**只在能确证归属（WSL 注册表、Docker 固定路径、Hyper-V 配置）时才标注"这是什么"**；
归属不明的，回答就是「我不知道这是什么，请在其管理工具里查看」，**不得凭文件名猜测，更不得列入删除建议**。

---

## 三、报告形态

清单每行必须给到：**名称 ｜ 体积 ｜ 类型 ｜ 年龄 ｜ 绝对路径 ｜ 档位 ｜ 一行理由**。

- 每类默认展示 40 条，其余折叠但**计入合计**（上游 `CategoryVM.cs:11,34`，并注明"勾选后一并计入"）。
- 排序：`Safe` 按体积降序 → `Blocked` → `Review` 按体积降序（`MainVM.cs:203-205`）。
- 「可安全清理」的汇总数字**只累加 Safe 且未 Blocked 的部分**；Review 另起一句
  "另有 X 也值得关注，是否清理由你决定" —— **两个数字绝不合并成一个"可释放 Y GB"**。
- 扫不到的部分（权限/系统占用）单列，并如实说"被锁定的系统文件，我无法查看其中的内容"，
  不要把差额含糊吞掉。
