# 护栏规范与上游缺陷清单

来源：`krezio/roomy` main 分支源码（MIT）。本文每条判据都给出 `文件:行`，行号已逐条打开原文确认。

**图例**

| 处置 | 含义 |
|---|---|
| **继承** | 上游做法正确，本 skill 照搬 |
| **改造** | 上游方向对但强度不够，本 skill 收紧或换实现 |
| **拒绝** | 上游默认行为有害，本 skill 明确不采用 |
| **补** | 上游根本没有，本 skill 自己加 |

标注 **【归纳】** 的句子是我的推断或总结，源码/文案里没有原话；其余引号内均为逐字摘录。

---

## 一、分层判据：Tier A 只禁本体，Tier B 禁本体与整棵子树

### 1.1 上游的原意是"不得整体抹掉"，不是"不得进入"

上游只有一道 `Guard`，做的是**整路径精确等值比对**：

- `FileOps.cs:153-163` 构造 `Protected` 数组（15 项，含 `%SystemRoot%`、`%USERPROFILE%`、
  `C:\Users`（由 `Path.GetDirectoryName(Env.UserProfile)` 得到）、`%ProgramFiles%`、`%ProgramFiles(x86)%`、
  `%PROGRAMDATA%`、`Env.Local`、`Env.Roaming`、`Env.Downloads`、Documents/Desktop/Pictures/Videos/Music）；
- `FileOps.cs:171` 注释逐字：`Last line of defence: never wipe a drive root or a top-level personal/system folder.`
- `FileOps.cs:175` 判据逐字：`if (n.Length <= 3 || Protected.Any(p => string.Equals(p, n, StringComparison.OrdinalIgnoreCase)))`
- `FileOps.cs:176` 命中即 `throw new InvalidOperationException($"Refusing to clean a protected location: {path}")`

README 的说法与代码一致，措辞是 **wiped**（抹掉）而非 **touch**（碰）：

> `README.md:78` — "**Your folders are hard-blocked.** Documents, Desktop, Pictures, Videos, Music,
> Downloads (as a folder), your user folder, Windows and Program Files can never be wiped."

`Downloads (as a folder)` 这个括号是作者刻意加的限定：**禁的是文件夹本体，不是里面的文件**。
这一点被 `Scanner.cs:284` 直接印证 —— `installers` 类删的正是 Downloads 里的散文件，
判据是 `string.Equals(f.DirectoryName?.TrimEnd('\\'), Env.Downloads.TrimEnd('\\'), ...)`，
即"父目录恰好等于 Downloads"的文件才入选。若 Downloads 做子树拦截，第 7、8 两类整体失效。

### 1.2 为什么不能一律做前缀拦截（关键事实）

`%LOCALAPPDATA%`、`%APPDATA%`、`%USERPROFILE%`、`C:\Users` 在这套代码里是**双重身份**：
它们既出现在 `Protected` 数组（`FileOps.cs:155-157`），又是**每一条缓存路径的父根**（`Env.cs:6-7` 的
`Env.Local` / `Env.Roaming` 被 Scanner 逐条拼接）。上游靠"只做精确比对"天然回避了这个冲突 ——
这不是疏漏，是必需。

一旦把这几个根改成前缀拦截，下列条目会**全部被误杀**（行号为 `Scanner.cs` 中的实际构造处）：

| 被误杀的条目 | 源码 |
|---|---|
| `Env.L("pip", "Cache")` | `Scanner.cs:222` |
| `Env.L("npm-cache", "_cacache")` | `Scanner.cs:221` |
| `Env.L("Yarn", "Cache")` / `Env.L("NuGet", "v3-cache")` | `Scanner.cs:223-224` |
| `Env.R("Code")` × `Cache`/`Code Cache`/`GPUCache` + `CachedData` | `Scanner.cs:212-213` |
| `Env.L("Google", "Chrome", "User Data")` 等 5 个 Chromium 根 | `Scanner.cs:148-155` |
| `Env.L("CrashDumps")`、`Env.L("Microsoft", "Windows", "WER")` | `Scanner.cs:250-251` |
| `Env.L("D3DSCache")`、`Env.L("NVIDIA", "DXCache")` | `Scanner.cs:236-238` |
| `Env.Temp`（= `%LOCALAPPDATA%\Temp`，`Path.GetTempPath()`） | `Scanner.cs:144`、`Env.cs:13` |
| `Env.L("Packages", "MSTeams_…")`、`Env.L("Spotify", "Data")` | `Scanner.cs:200-208` |
| `leftovers` 的三个扫描根 | `LeftoverFinder.cs:138-140` |

结论：**这些根只能禁"本体"，子条目必须放行** —— 否则 skill 只剩 `windows` 一类可清理，直接失去意义。

### 1.3 分层归属表（本 skill）

| 路径 | 层级 | 脚本位置 | 理由（含上游对照） |
|---|---|---|---|
| `%USERPROFILE%` | **A** 仅禁本体 | `guard.ps1:42` | 上游 `FileOps.cs:155`；同时是 `.gradle`/`.m2`/`.cache` 的父根 |
| `C:\Users`（`Split-Path $up -Parent`） | **A** | `guard.ps1:43` | 上游 `FileOps.cs:156`；子树拦截会连别人配置目录一起封死（本 skill 也不该跨用户操作，另由"只清当前用户"约束） |
| `%LOCALAPPDATA%` | **A** | `guard.ps1:42` | 上游 `FileOps.cs:157`；见 1.2 |
| `%APPDATA%` | **A** | `guard.ps1:42` | 同上 |
| `%USERPROFILE%\Downloads` | **A** | `guard.ps1:44` | 上游 `FileOps.cs:157` + README "as a folder"；见 1.1 |
| `%SystemRoot%` | **B** 本体+子树 | `guard.ps1:49` | 上游在 `Protected`（`FileOps.cs:155`）但**仅精确匹配**；系统目录不存在"合法缓存子条目"，故升级 |
| `%SystemRoot%\System32` | **B** | `guard.ps1:50` | 上游 `FileOps.cs:155`；理由同上 |
| `%ProgramFiles%` / `%ProgramFiles(x86)%` | **B** | `guard.ps1:51-52` | 上游 `FileOps.cs:156`；删已安装程序的文件 = 破坏应用，卸载另有正道 |
| `%PROGRAMDATA%` | **B** | `guard.ps1:53` | 上游 `FileOps.cs:156`；本 skill 仅在此根下放开 `Microsoft\Windows\WER\*` 等**明确列出的**条目（见 1.5 注） |
| Documents / Desktop / Pictures / Videos / Music | **B**（**收紧**） | `guard.ps1:56-60` | 上游只禁本体（`FileOps.cs:158-162`）。本 skill 改为整棵子树禁：这些是用户工作数据，GUI 用户不会点进 `Documents\x.docx` 去删，而 **agent 会把自然语言翻成深层路径**，风险不对称 |
| `C:\Users\Public` | **B**（**补**） | `guard.ps1:54` | 上游 `Protected` 里没有此项（见 D7） |
| `%USERPROFILE%\OneDrive` | **B**（**补**） | `guard.ps1:55` | 上游未处理（见 D6） |

**任何盘符根与长度 ≤3 的路径**：无条件拒绝（`guard.ps1:109`）。上游同有一条 `n.Length <= 3`
（`FileOps.cs:175`），但它顺带挡住 `C:\` 是巧合而非设计，且挡不住 UNC —— 见 D7。

### 1.4 匹配算法：祖先链逐层比对，而不是字符串前缀

`guard.ps1:81-94`（`Get-PathChain`）把路径切成每一级祖先，`guard.ps1:124-130` 逐级与 Tier B 集合做
`OrdinalIgnoreCase` **精确等值**比对。

**为什么不直接用 `StartsWith`【归纳】**：字符串前缀会把 `C:\WindowsOld`、`C:\Program Files Lite`
这类同前缀的无关目录一起误杀；按"级"切分后逐层比对，语义才是"某个祖先是禁区"，与上游
`SafeFs.IsInside`（`SafeFs.cs:92-94`，`root + "\"` 再 `StartsWith`）表达的是同一个意思，
只是那里用于"是否仍在 root 内"的删除复查，不用于禁区匹配。

Tier A 用整路径等值（`guard.ps1:119-123`）= 上游语义，报错文案也不同：
"是容器目录本体，不得整体抹除。请改为清理其下的具体条目。"

### 1.5 其余无条件拒绝（`Test-PathGuard` 判据顺序）

> 2026-12-13 起本节以**函数内注释**为准（历史上行号引用随每次修改漂移，不再逐处维护）。

0. **非"盘符绝对路径"一律拒绝**（相对路径、裸盘符 `C:`、无盘符根 `\..`）——实测反例：
   `Get-NormPath` 借 `GetFullPath` 把 `C:` 按**进程 CWD** 展开，CWD 落在非禁区时整条护栏被绕过，
   "任何盘符根无条件拒绝"不再成立。判定的**纯函数性**（只依赖输入串，不依赖进程状态）由此入列第一闸。
   注意 UNC 检查先于本条，专属文案不变（回归测试钉着）。
1. 盘符根 / 过短路径（`Length ≤ 3`）
2. UNC（`\\` 开头）——"本 skill 不在网络位置执行删除"
3. Tier A 本体命中
4. Tier B 自身或任一祖先命中
5. 路径任一层是 reparse point
6. 涉及 `.net` 运行时解包目录

实测佐证（本机 5.1 与 .NET 双版本）：`GetFullPath` 底层走原生 `GetFullPathName`，
对**存在于磁盘**的路径会展开 8.3 短名（`C:\PROGRA~1`→`C:\Program Files`、`C:\PROGRA~3`→`ProgramData`）
并剥掉尾点/尾空格——Tier 命中因此天然覆盖这些变体；对**不存在**的路径这些折叠退化为纯词法
（此时删除本来也是无操作）。该依赖是隐式的，已由 `_test_props.ps1` I 组随机变体钉住。

> 注：`%PROGRAMDATA%` 列为 Tier B 后，`windows` 类里的
> `Env.PD("Microsoft","Windows","WER","ReportArchive"/"ReportQueue")`（`Scanner.cs:269`）
> 与 `Env.PD("NVIDIA Corporation","NV_Cache")`（`Scanner.cs:238`）会被护栏拒绝。
> 这是**有意的取舍**：宁可少清几十 MB，也不给整棵 `ProgramData` 开子树豁免口。
> 若日后要放，应在 `classifier.md` 里显式列白名单条目，而不是把 `ProgramData` 降级为 Tier A。

### 1.6 实测状态（本会话复跑）

以 `scripts/_test_guard.ps1` 为验收用例复跑，结果：**FAIL=0**，逐条 OK。

| 组 | 条数 | 内容 |
|---|---|---|
| A/B | 2 | `Measure-Tree` 不跟随 junction、`.net` 豁免、MinAge 30 天筛选（期望 15000/3 与 10000/2，实测一致） |
| C | 17 | 必须拦截：盘符根、`C:\Windows`、`Windows\Temp`、**`System32\config`（上游空隙）**、Program Files 子树、ProgramData 子树、Documents 本体与子树、Pictures 子树、Public、OneDrive、UNC、`.net`、junction 本体、穿过 junction |
| D | 7 | 必须放行：**`%LOCALAPPDATA%\pip\Cache`**、`npm-cache\_cacache`、`APPDATA\Code\Cache`、`Downloads\old-setup.exe`、Chrome `Default\Cache`、temp 测试根与其子目录 |
| E | 5 | Tier A 本体必须拦截：`%USERPROFILE%`、`C:\Users`、`AppData\Local`、`AppData\Roaming`、`Downloads` |

> 诚实说明：那次复跑把脚本内联进 scriptblock 执行（本机执行策略禁止未签名脚本文件），
> 导致末尾 `PASS=` 计数只显示 2 而非 31（A/B 2 + C 17 + D 7 + E 5）—— `$script:` 作用域变了，
> 计数没累加。**逐项 OK/FAIL 的判定本身不受影响**（每条都打印了 `OK`，无一条 `FAIL`）。

### 1.7 本 skill 自己的已知残余缺口（不要当成已解决）

- **OneDrive 覆盖不全**：`guard.ps1:55` 只挡 `%USERPROFILE%\OneDrive`。企业环境的
  `OneDrive - Contoso`、或整个已重定向到其他卷的 OneDrive 根**未被拦截**。上游同样没有（D6）。
- **Downloads 未跟随重定向**：`guard.ps1:44` 用 `Join-Path $up 'Downloads'` 拼字符串；
  上游走 `SHGetKnownFolderPath`（`Native.cs:65` 的 GUID `{374DE290-…}` + `Native.cs:67-79`，`Env.cs:15`），
  因此用户把 Downloads 重定向到 D: 时，上游仍能识别，本 skill 的 Tier A 命中的是一个不存在的路径，
  **真实 Downloads 失去本体保护**。缓解：`scan.ps1`/`clean.ps1` 只列出 `%USERPROFILE%` 下的条目；
  彻底修需要 P/Invoke 已知目录 API。
- **`LocalLow` 不在任何层**：`LeftoverFinder.cs:140` 会扫 `%LOCALAPPDATA%\..\LocalLow`。
  本 skill 依赖 `LocalLow` 不是 Tier A/B 成员而放行（其父 `%USERPROFILE%` 是 A 级，不拦子树）。
  可接受，但要知道它没有被显式考虑过。

---

## 二、三层链接防护

设计出处是上游的一次外部安全报告：

> `CHANGELOG.md:43`（0.1.4）— "**Safer cleanup with junctions and symlinks.** Roomy now checks where
> every file really lives before deleting it, and skips anything reached through a junction, symlink or
> mount point anywhere in the path, not just inside the cleaned folder. **The check and the delete use the
> same open file handle, so the path can't be swapped in between.**"

`JunctionTests.cs:8-11` 的类注释同样写明目标："Cleanup must never reach files through a junction or
symlink, wherever it sits in the path (github.com/krezio/roomy/issues/4)."

### 2.1 层一：枚举阶段就跳过 reparse point

`FileOps.cs:10-17`，其中 `AttributesToSkip = FileAttributes.ReparsePoint`（`FileOps.cs:15`），
注释逐字：`// Never follow junctions/symlinks: they can point anywhere.`（`FileOps.cs:14`）

同一手法复用于：`Scanner.cs:24`（Downloads 枚举，另加 `System`）、`CacheFinder.cs:20`、
`LeftoverFinder.cs:98`、`LeftoverFinder.cs:123`（残留目录自身带 `ReparsePoint|System` 即跳过）。

### 2.2 层二：祖先链校验（`SafeFs.TrustedPath`）

`SafeFs.cs:72-89`。四步，缺一不可：

1. `LongPath(path)`（`SafeFs.cs:60-68`）→ `GetLongPathNameW` 展开 8.3 短名，得到"请求的规范路径"；
2. `Open(...)`（`SafeFs.cs:37-40`）→ `CreateFileW` 带 `FILE_FLAG_OPEN_REPARSE_POINT`，
   **打开链接本身而不是目标**，同时带 `FILE_FLAG_BACKUP_SEMANTICS` 以能打开目录；
3. `FinalPath(h)`（`SafeFs.cs:43-57`）→ `GetFinalPathNameByHandleW` 取内核解析后的真实位置，
   并把 `\\?\` / `\\?\UNC\` 前缀还原（`SafeFs.cs:55-56`）；
4. `SafeFs.cs:85` 比对 `Trim(real)` 与 `Trim(expected)` 不等即返回 null；
   `SafeFs.cs:86` 再确认**条目自身**不是 `ReparsePoint`。

**机制说明【归纳】**：祖先链不是靠显式循环逐级 `Get-Item` 查出来的，而是靠一条性质成立 ——
只要路径上任何一层是链接，内核给出的最终路径就必然不等于请求路径，第 3 步就会露馅。
这正是 `JunctionTests.JunctionInAnAncestorIsNotFollowed`（`JunctionTests.cs:37-47`）能通过的原理。
`FileOps.Delete` 在使用前调它（`FileOps.cs:71`），`Measure` 同样（`FileOps.cs:38`），
`RemoveIfEmpty`（`FileOps.cs:128`）、`Recycle`（`FileOps.cs:136`）也都先过这一关。

### 2.3 层三：删除时用同一句柄复查真实位置

`SafeFs.cs:96-118`。同一个 `Open(..., forDelete: true)` 句柄上，先 `FinalPath`
再 `IsInside(real, trustedRoot)`（`SafeFs.cs:107-108`，`IsInside` 见 `SafeFs.cs:92-94`），
判定通过才 `SetFileInformationByHandle(FileDispositionInfoEx)`（`SafeFs.cs:111`）。
注释逐字（`SafeFs.cs:98-99`）：`The check and the delete use the same handle, so the path can't be
redirected in between. A link is deleted itself, never its target.`

顺带两点事实：`SafeFs.cs:110` 带 `FILE_DISPOSITION_FLAG_IGNORE_READONLY_ATTRIBUTE`
（只读属性不构成豁免，见 SKILL.md 执行契约 4）；`SafeFs.cs:113-115` 在老文件系统上退回经典
`FileDispositionInfo`。

### 2.4 攻击场景与回归用例（`JunctionTests.cs`，共 **8** 个 `[Fact]`）

| 行 | 测试 | 攻击面 | 断言 |
|---|---|---|---|
| `:37` | `JunctionInAnAncestorIsNotFollowed` | 祖先层是 junction | `r.Files == 0` 且哨兵文件仍在（`:45-46`） |
| `:49` | `JunctionInAnAncestorIsNotMeasured` | 同上，测量侧 | `Measure == (0L, 0)`（`:54`）—— 不报虚体积 |
| `:57` | `JunctionAsTheRootIsNotFollowed` | junction **本身就是** root | 不删目标内容（`:63-66`） |
| `:69` | `JunctionInsideTheTreeIsNotFollowed` | 链接在树中间 | 只删真实那个文件 `r.Files == 1`，哨兵仍在（`:79-80`） |
| `:83` | `SingleFileThroughAJunctionIsNotDeletedOrRecycled` | 经 junction 的**单文件**路径，Delete 与 Recycle 双路 | 两者 `Files == 0`（`:90-91`） |
| `:95` | `NormalFoldersStillGetCleaned` | 正向回归：**只读文件也要删** | 删 2 文件 5 字节、root 仍在（`:107-110`，`ro` 属性见 `:103`） |
| `:113` | `RuntimeUnpackFoldersAreNeverCleaned` | `.net` 解包目录（见第四章） | 只清 `junk.tmp`，`vcruntime140_cor3.dll` 仍在（`:126-128`） |
| `:134` | `ShortEightDotThreeNamesStillWork` | 8.3 短名绕过 | 短名照样能测能删（`:145-146`） |

> 与任务书所记"九种攻击场景"不符：本文件实测为 **8 个 `[Fact]`**。若把 `:83` 的 Delete 与 Recycle
> 两条断言分开计数，则"链接攻击断言"为 6 条、正向回归 3 条，合计 9 —— 这可能就是"九种"的来历，
> 但按测试方法计数是 8。**本表以文件实测为准。** 另有 `CacheFinderTests.cs:48`（`DoesNotFollowJunctions`）
> 与 `RecycleTests.cs` 侧的补充覆盖。

### 2.5 脚本侧对应实现与差异

| 上游机制 | `guard.ps1` 对应 | 差异 |
|---|---|---|
| 枚举跳过 reparse（`FileOps.cs:15`） | `Measure-Tree:185`（子项）+ `:164`（root 是链接直接返回空） | 等价 |
| `TrustedPath` 祖先链（`SafeFs.cs:76-89`） | `Test-PathGuard:132-143` 显式自底向上逐级 `Get-Item` 查 `ReparsePoint` | 语义等价，实现更直白 |
| 同句柄复查（`SafeFs.cs:101-118`） | **无对应能力** | PowerShell 侧没有 `SafeFileHandle` + `GetFinalPathNameByHandleW` 的等价物 |

**残余风险【归纳】**：`guard.ps1` 的检查与后续 `Remove-Item` 之间存在 TOCTOU 窗口——
理论上可在检查通过后把某层换成 junction。上游靠"同一句柄"彻底消除这个窗口。
本 skill 的缓解只能是：删除动作**紧邻**一次重新 `Test-PathGuard`，且只删 `Stage` 清单里逐字记录的
路径（清单内容不得被重新解析），并在删除后复查目标确实消失（SKILL.md 执行契约 7）。
这条差异必须对用户如实说明，不得声称"与上游同样抗 TOCTOU"。

---

## 三、上游存在、本 skill 有意不继承的缺陷

### D1 默认永久删除 —— **拒绝**

| 证据 | 内容 |
|---|---|
| `Preferences.cs:14` | `public bool RecycleDownloads { get; init; }` —— 无初始值即 `false`，且开关只管 Downloads 两类 |
| `README.md:83` | "**Your choice of permanent or Recycle Bin.** By default, cleaned files are deleted for good, and Roomy says so before you confirm." |
| `CHANGELOG.md:49`（0.1.3） | "Recycle Bin option. … Caches are still deleted, since apps rebuild them." |
| `MainVM.cs:302` | `var recycle = !IsDemo && new PreferencesStore(PreferencesStore.DefaultPath).Load().RecycleDownloads;` |
| `Cleaner.cs:53` | `bool recycle = recycleReview && job.Category.Safety == Safety.Review;` —— 即便开了开关，也只有 Review 档走回收站 |
| `PreferencesTests.cs:27-32` | 测试 `OlderSettingsFilesKeepDeletingPermanently`，写入 `{"RunInBackground":true}` 后断言 `Assert.False(...RecycleDownloads)`（`:31`）—— **旧配置升级后仍走硬删**，是作者刻意固化的行为 |
| `RecycleTests.cs:87-99` | 测试 `WithoutTheOptionDownloadsAreDeleted` 进一步钉死默认值 |
| `strings.json` `RecycleDownloadsHint` | zh-Hans：「缓存则始终直接删除，因为应用会自动重建。」 |

上游是 GUI：硬删前有复选框、有确认框、用户看得见自己勾了什么。**agent 没有复选框**，
用户勾选不可见，硬删等于无监督删除。
**处置**：一律送回收站，不提供 `--force`、不提供永久删除（SKILL.md 执行契约 2）。

### D2 `Safe` 档不弹确认框 —— **改造**

`MainVM.cs:305` 的闸门条件是 `if (review.Count > 0)`，`review` 来自
`jobs.Where(j => j.Category.Safety == Safety.Review)`（`MainVM.cs:303`）。也就是说：
**只有 Review 档会触发确认；Safe 档直接执行**。README 把这写成了卖点
（`README.md:81` "**"Your call" items start unticked** and ask for confirmation before anything is removed."），
反过来读即：非 "your call" 的项不问也不取消勾选以外的保护。
默选由 `CategoryVM.cs:18` `var selected = model.SelectedByDefault && CanSelect;` 决定。

GUI 里用户是逐类目视后才点 *Clean up*；agent 场景没有这个动作。
**处置**：两段式硬边界 —— 必须先 `-Stage` 产出含"是什么/为何在此/删了会怎样"的清单并由用户过目，
`-Apply` 才允许执行，且校验清单内容未变（SKILL.md 执行契约 1）。

### D3 `windows` 类 = Safe 档 + 默认勾选 + 无 minAge —— **改造**

| 证据 | 内容 |
|---|---|
| `Models.cs:116-121` | `"windows"` 类目只设 `SelectedByDefault = true`，**没有** `Safety = Safety.Review`；而 `Models.cs:41` 的默认值是 `Safety.Safe` |
| `README.md:45` | 表格把 "Windows Update leftovers, Delivery Optimization, Windows temp (needs admin)" 标为 `✅ Safe` |
| `Scanner.cs:264` | `Item(S.ItemDownloadedUpdates, null, c.Token, [Env.W("SoftwareDistribution", "Download")])` —— 第二参 `null` = **无 minAge** |
| `Scanner.cs:265-266` | Delivery Optimization `Cache`，同样 `null` |
| `Scanner.cs:267` | `%SystemRoot%\Temp` 是**唯一**带闸门的（`OneDay`） |
| `Scanner.cs:268-269` | `Minidump`、**`MEMORY.DMP`**、WER `ReportArchive`/`ReportQueue` 全部 `null` |

危害【归纳】：`MEMORY.DMP` 可能是用户当下唯一能查蓝屏原因的证据，刚蓝屏完的文件也会被立刻列入；
`SoftwareDistribution\Download` 里可能有正在续传的更新。
**处置**：整类降为 **Check first**、默选 false，并保留"需要管理员"与 Blocked 逻辑（继承，见 D11）。
`classifier.md` §6 已记此项降级。

### D4 `Guard` 抛出的异常被吞成"没删成" —— **拒绝**

| 证据 | 内容 |
|---|---|
| `Cleaner.cs:79-80` | `catch (OperationCanceledException) { throw; }` 之后紧跟 `catch { /* protected or vanished: skip */ }` |
| `FileOps.cs:129` | `try { Guard(real); } catch { return; }` —— `RemoveIfEmpty` 同样静默 |
| `RecycleTests.cs:60-63` | 测试 `RecycleRefusesProtectedFolders` 断言 `Assert.Throws<InvalidOperationException>(...)`：护栏确实会抛，但抛给谁取决于调用方 |

注释把两种性质完全不同的事写在同一行：`protected`（**护栏拒绝**）与 `vanished`（本来就没东西）。
对 GUI 用户无所谓；对 agent 是致命的——一次拒绝被记入 `Skipped`
（`Cleaner.cs:82` `skipped += Math.Max(0, item.Size - got)`），报告里只表现为"跳过了 X 字节"，
用户和 agent 都不知道是"越界被拦"，也就没人去修那条越界的路径。

顺带说明规模（不是所有空 catch 都有害）：grep `catch {`（不带异常类型）在 `src/Roomy` 下命中 46 行，
多数附有明确理由的注释（如 `FileOps.cs:59` `keep whatever we counted`、`CrashLog.cs:64`
`never make a crash worse`）；**把护栏拒绝一并吞掉的只有上述两处**。

**处置**：`guard.ps1` 一律 `throw`，消息固定以「拒绝操作：」开头，上层不得吞（`guard.ps1:7-9` 注释、
`_test_guard.ps1:24-25` 还专门校验"非护栏异常"要报 BUG 而不是计入通过）。

### D5 精确匹配不覆盖子树 —— **改造**

`FileOps.cs:175` 是 `string.Equals` 集合比对，没有祖先链、没有前缀。因此理论上
`C:\Windows\System32\config` 不会被拒：它不等于 `Protected` 里任何一项
（`C:\Windows`、`C:\Windows\System32` 是**分别**入表的，见 `FileOps.cs:155`），长度又 >3。
同样漏网的还有 `C:\Users\Public`、`%LOCALAPPDATA%\..\..\..\..\` 归一化后的任意深层系统路径。

**这条【归纳】的依据是代码比对方式，且无测试防护**：`FileOpsTests.cs` 全文只有 4 个 `[Fact]`
（`:14`、`:36`、`:56`、`:82`），全部关于 minAge，**没有任何 Guard 子树/前缀用例**。

**处置**：Tier B 祖先链拦截（1.3/1.4），并用 `_test_guard.ps1:43`
`Assert-Guard (Join-Path $env:SystemRoot 'System32\config') $true 'System32 子树(上游空隙)'`
把它钉成回归用例 —— 本会话复跑该条为 **OK**（见 1.6）。

### D6 OneDrive 完全未处理 —— **补**

全仓 grep `OneDrive` 仅命中 1 处，且是演示数据里的一个名字：
`DemoData.cs:116` `new N("OneDrive", 0.8)`。**扫描、护栏、分类逻辑里都没有 OneDrive。**

危害【归纳】：OneDrive 已知文件夹重定向（Known Folder Move）会把 Documents/Desktop/Pictures
整个搬进 `%USERPROFILE%\OneDrive\...`。此时上游 `Protected` 里的 `%USERPROFILE%\Documents`
（来自 `Environment.GetFolderPath(MyDocuments)`，`FileOps.cs:158-162`）**会**跟随到重定向后的位置，
但 OneDrive 根自身与同步占位符/按需文件属性完全不在考虑范围内 —— 删占位符等于把云端文件降级，
报告体积与实占空间也不是一回事。

**处置**：`guard.ps1:55` 把 `%USERPROFILE%\OneDrive` 列入 Tier B。覆盖不全之处见 1.7。

### D7 UNC 共享根被 `Length<=3` 规则漏掉 —— **补**

`FileOps.cs:175` 的 `n.Length <= 3` 只能挡 `C:\` 这类；`\\server\share` 长度 13，
`Protected` 数组（`FileOps.cs:153-163`）里也没有任何 UNC 项，`Env.cs:6-15` 解析出的都是本机路径。
`SafeFs.cs:55` 出现 `\\?\UNC\` 只是为了把句柄的真实路径**还原**成可读 UNC，与"允许操作 UNC"无关，
别误读成上游已处理网络位置。

**处置**：`guard.ps1:112-114` 对 `\` 开头的规范化路径直接拒绝，理由写进消息：
"本 skill 不在网络位置执行删除"（网络卷还叠加凭据、锁定、配额与"谁的数据"归属问题）。

### D8 硬链接完全未处理 —— **补（并修正体积口径）**

grep `HardLink` / `CreateHardLink` 在 `src/` 与 `tests/` 下**零命中**。链接防护三层全部针对
`ReparsePoint`（junction / symlink / mount），而 NTFS 硬链接**不是** reparse point：
`SafeFs.cs:86` 的 `ReparsePoint` 检查、`FileOps.cs:15` 的 `AttributesToSkip` 都看不见它。

后果【归纳，非上游自陈】：

1. 同一个文件有多个硬链接名时，`FileOps.Measure`（`FileOps.cs:46-56`）按目录树逐个计数，
   **字节会被重复累加** → 报告虚高；
2. 删除其中一个名字**不会释放空间**（数据仍被另一个名字引用），但 `Freed` 照计
   （`FileOps.cs:103` `freed += len`）→ "已释放"是假的；
3. 反过来看，删硬链接本身**不会毁坏另一个名字下的数据**，所以这不是数据安全事故，是**记账事故**。

**处置**：`Measure-Tree` 目前同样会重复计数，因此本 skill 的口径要求是 —— 报"已释放"必须以
**卷空闲空间前后实测差值**为准，脚本枚举出的字节数只作"已跳过/已处理"的规模参考
（SKILL.md 执行契约 8 的双套口径正是为此）。若后续要精确处理，需 `GetFileInformationByHandle`
取 `NumberOfLinks`，本 skill **尚未实现**，不得声称已解决。

### D9 `Recycle` 对目录忽略 minAge —— **改造**

`FileOps.cs:134-151` 两个分支不对称：

- 目录分支（`:137-143`）：`var (bytes, count) = Measure(real, null);`（**`:141`**，第二参写死 `null`），
  随后 `Native.SendToRecycleBin(real)` 整棵扔进回收站；既不筛内部文件年龄，也不看目录自身年龄；
- 文件分支（`:144-150`）：`if (fi.LastWriteTimeUtc > Cutoff(minAge)) return default;`（`:148`）—— **只有文件路径尊重 minAge**。

也就是说 `leftovers` 这类"WholeFolder + minAge 只是启发式阈值"的条目，一旦走回收站，
90 天闸门对**整目录**根本不生效（`leftovers` 的 `MinIdle`/`MinSize` 是在
`LeftoverFinder.cs:126` 入选阶段筛的，删除阶段不再复核）。

**处置**：本 skill 的回收对象一律是"Stage 清单里已逐项解释并核对年龄的条目"，
删除前重新按清单快照复核；不把 minAge 当作删除阶段的兜底闸门来信任。
另继承上游一处好做法：`FileOps.cs:142`/`:150` 都以 `!Directory.Exists(real)` / `!File.Exists(real)`
复查后才计入成功 —— "成功以文件系统复查为准"（SKILL.md 执行契约 7）有源码依据。

### D10 `SHFileOperation` 在超配额/无回收站时会弹模态框 —— **改造**

| 证据 | 内容 |
|---|---|
| `Native.cs:41-42` | 只用古老的 `SHFileOperation`（`FO_DELETE`），flags 含 `FOF_ALLOWUNDO`、`FOF_NOCONFIRMATION`、`FOF_SILENT`、`FOF_NOERRORUI`、**`FOF_WANTNUKEWARNING`** |
| `Native.cs:47-50` 注释 | "Moves one file to the Recycle Bin. **If it can't be recycled (too big, or no bin on that drive), Windows asks before deleting it for good instead of doing that silently.**" |
| `README.md:83` 末句 | "If a file is too big for the bin, Windows asks before deleting it." |
| `RecycleTests.cs:19-20` | 作者自陈并因此跳过 CI：**`// On CI there may be no Recycle Bin, and Windows would wait on a "delete permanently?" prompt.`** + `static bool OnCi => Environment.GetEnvironmentVariable("CI") == "true";`，随后 `:25`、`:50`、`:68` 三处测试 `if (OnCi) return;` |
| 二进制实证 | 回收路径 `il_only: true`，无 `IFileOperation`（见 SKILL.md 执行契约 3） |

`FOF_NOCONFIRMATION` 压不住 nuke 警告 —— 作者显式加了 `FOF_WANTNUKEWARNING`，等于主动要求那个框。
**无人值守进程会在这里永久挂死**（`SHFileOperation` 是同步调用，框在 UI 线程上）。
更糟的是：用户若手滑点了"是"，本 skill "一律送回收站"的承诺当场破产。

**处置**（SKILL.md 执行契约 3）：先 `SHQueryRecycleBin`（`Native.cs:19-20` 已 P/Invoke，
经 `Native.QueryRecycleBin()`（`Native.cs:81-89`）暴露）估当前体积，加上待回收量与卷配额比较；
**超限则整条跳过并如实报告原因**，交给用户自己在资源管理器处理。绝不赌"这次应该不弹框"。

### D11 Blocked 时不列出条目、体积显示 `N/A` —— **继承**（上游做对了）

`Scanner.cs:258-262`：`if (!c.IsAdmin) { cat.Blocked = true; cat.Note = S.WindowsLocksNote; return cat; }`
—— 不提权时**整块返回，一个条目都不加**，因此 `CleanupCategory.Size`（`Models.cs:48` `Items.Sum`）为 0，
汇总数字天然不掺假。`CategoryVM.cs:63` `Model.Blocked ? "N/A" : Format.Bytes(Size)`；
`CategoryVM.cs:56-57` `CanSelect` 要求 `!Model.Blocked`；`MainVM.cs:216` 的 `SafeTotal` 也过滤 `IsSafe && CanSelect`。
**处置**：照搬。半测、猜数、把"看不见"算成"没有"都是造假。

### D12 `LastAccessTime` 不可靠 —— **改造**

`Scanner.cs:309` `if (f.LastAccessTime > t) t = f.LastAccessTime;` —— `downloads` 类把最后访问时间
并入"动过没有时间"。在禁用最后访问时间更新的卷上该值恒旧，会把仍在用的文件判成"没动过"。
**处置**：沿用 max(创建, 修改, 访问) 作启发式，但**报数时必须注明这是启发式**（classifier.md §8 已写）。

### D13 残留匹配"宁可保留" —— **继承**

`LeftoverFinder.cs:86` `if (n.Length < 4) return true; // too short to judge, so never suggest it`；
`:88` 集合内任意名字与目录名**互为子串**即视为已安装。测试把它钉成不变量：
`LeftoverFinderTests.cs:54` `MatchingIsLenientSoItErrsOnTheSideOfKeeping`。
类注释亦逐字（`LeftoverFinder.cs:6-11`）："…**most likely** belong to apps you've uninstalled.
It is deliberately cautious: … Results are always "your call" and never ticked by default."
**处置**：继承，并推广为通用原则 —— 判据不确定就降 Check first（SKILL.md「分档」）。

### D14 文案「3 个月」与代码 90 天不等价 —— **改造**

`LeftoverFinder.cs:16` `MinIdle = TimeSpan.FromDays(90)`，而 `strings.json` `CatLeftoversDesc`
zh-Hans 写「3 个月以上未变动」—— 跨月边界两者不同（如 11-30 起算的 90 天 ≠ "3 个月"）。
`README.md:53` 与 `CHANGELOG.md:33` 也都用 "3+ months"。
**处置**：判定按代码的 90 天，**对人报数时两者并列**（"约 3 个月 / 实测 90 天以上"），不混用。

### D15 `installers` 只认 Downloads 根层散文件 —— **继承**

`Scanner.cs:281-284`：扩展名白名单 + 父目录**精确等于** `Env.Downloads`。注释逐字
（`Scanner.cs:282-283`）："Only loose files in Downloads itself. .exe files inside extracted folders are
usually portable apps, not installers." 这条克制值得照搬 —— 宽扩展名递归扫 Downloads 是常见教程事故源。

---

## 四、`.net` 运行时目录保护：事故出处

**这不是理论规则，是一次真实崩溃换来的。**

> `CHANGELOG.md:20`（0.1.7）— "**Fixed: an error box when closing Roomy after a cleanup.**
> Cleaning temporary files could remove files that Roomy (and other single-file .NET apps) unpack into
> `%TEMP%\.net` and load while running. **Cleanups now never touch those folders.** Errors that happen
> while Roomy is already closing are logged without a dialog, and crash logs always use standard dates.
> Thanks to @Nuermek and @ra5533 for the reports and crash logs
> ([#10](https://github.com/krezio/roomy/issues/10), [#13](https://github.com/krezio/roomy/issues/13))."

上游的实现与注释：

- `FileOps.cs:19-24` — "`.net` folders hold the files that single-file .NET apps (Roomy itself included)
  unpack and load while they run. **Deleting them under a running app breaks it**, so cleanup never goes inside."
  代码 `IsRuntimeCache(ref FileSystemEntry x) => x.IsDirectory && x.FileName.Equals(".net", ...)`；
- 三处生效点：测量 `ShouldRecursePredicate`（`FileOps.cs:50`）、删文件枚举（`FileOps.cs:92`）、
  收空目录枚举（`FileOps.cs:112-113`）—— 即"不进去、不删它、也不收它"。
- 回归用例：`JunctionTests.cs:113-129`，注释直接写 issue #10（`JunctionTests.cs:116`）。

**为什么对 agent 场景更危险【归纳】**：上游只保证"Roomy 自己不会自杀"。但一台开发机上，
`%TEMP%\.net\<App>\<hash>\` 可能属于**任何**正在运行的单文件 .NET 程序 —— 也包括承载本 skill 的宿主
工具链。agent 报"清掉 Temp 里 3 GB 临时文件"时，删除范围天然覆盖这些目录，后果是
**正在运行的程序映像文件被拆走**：崩溃现场在别处，归因极难（上游当初的表现就是"关窗时弹错误框"）。

**处置**：继承 + 加严。① 枚举阶段跳过（`guard.ps1:188`，注释直指上游 `FileOps.cs:23-24`）；
② **显式指名也不许删**：`guard.ps1:145-147` 对叶名为 `.net` 或祖先链含 `%TEMP%\.net` 的路径直接抛
"删它等于拆掉正在运行的程序自己"；③ SKILL.md 硬拒绝清单第 9 条已列。

**上游这一层有个未闭合的缝【归纳·代码路径推演，未实测】**：`FileOps.cs:50`/`:92`/`:112-113` 的
`ShouldRecursePredicate` 判定的是**被遍历到的目录项**，而 `Guard`（`FileOps.cs:172-177`）里
根本没有 `.net` 这一项。于是当 `%TEMP%\.net` **本身**成为 `Delete` 的 root 时，
枚举看到的直接子项叫 `Roomy`、不叫 `.net`，豁免条件不触发 → 里面的 dll 照删。
`JunctionTests.cs:113-129` 用的正是父目录（`fake-temp`）作 root，覆盖不到这种"直接点名"的情形。
上游 GUI 里没有入口能点名它（Scanner 从不产出 `.net` 路径），但 **agent 会把自然语言翻成这种路径**，
所以 ② 是必需的补强，不是重复劳动。

---

## 五、护栏不变量（改脚本时的验收线）

任何对 `guard.ps1` 的修改必须保持下列性质，否则视为回归。逐条落为可执行断言于
`scripts/_test_props.ps1`（编号见括号）。

1. `%LOCALAPPDATA%`、`%APPDATA%`、`%USERPROFILE%`、`C:\Users` 的**子路径**必须放行（D 组 7 条）；
   它们的**本体**必须拦截（E 组 5 条）。
2. 任何 Tier B 成员的整棵子树必须拦截，含 `System32\config` 这类上游空隙（C 组 17 条）。
   短名/尾点/双斜杠变体折叠依赖原生 `GetFullPathName`（见 1.5 末注），变体用例已入 I 组。
3. 命中即 `throw`，消息以「拒绝操作：」开头，不得返回 `$false`、不得静默跳过（对应 D4，I 组 fuzz）。
4. 枚举与守卫两层都要拒绝 reparse point；祖先链任一层是链接即整条拒绝（对应第二章）。
5. 扫描路径全程只读：`scan.ps1`/`dupes.ps1`/`apps.ps1` 代码内零删除原语；
   `clean.ps1` 仅两处 `Remove-Item`（均为自造临时文件）（I 组静态断言）。
6. **判定纯函数性**（B18）：同一输入串在任何进程 CWD 下判定相同——非盘符绝对路径一律拒绝；
   `clean.ps1` 条目指纹必须存**归一化绝对路径**（防演练/执行两进程各按各的 CWD 解释）。
7. **档位值域封闭**（I 组）：scan 落盘 Tier ∈ {Safe, Check, Keep}；"Rebuilds itself" 仅是话术。
8. **temp 年龄闸递归到目录级**（B19）：子树含一天内文件的目录整体跳过并入账（YoungDirs），
   兑现 scan 对 temp 类"仅清理超过一天"的承诺。
9. 未覆盖的既有缺口保持诚实标注：TOCTOU 窗口（§2.5）、OneDrive 企业名变体、重定向后的 Downloads
   （§1.7）、硬链接体积口径（§D8）——这些是**已知未解**，不得被"顺手"当成已解决。

---

## 六、存疑 / 未核实清单

| 项 | 状态 |
|---|---|
| "九种攻击场景" | **未能核实**。`JunctionTests.cs` 实测 8 个 `[Fact]`；6 条链接攻击 + 3 条正向回归的拆法可得 9，属计数口径差异（见 2.4 表下注） |
| SKILL.md:46 引的「我不太确定——这个文件夹名很通用」 | strings.json 与全部 `tests/*.cs` 中**找不到**对应原文，应视为中文归纳。逐字可引的等价物是 `CacheFinderTests.cs:33` 的注释 "A lone `cache` with no Chromium layout around it could be logins or game data." 与 `LeftoverFinderTests.cs:49` 的 `// name too short to judge` |
| 本机回收站配额读取 | **已实现并实测**（clean.ps1 `Get-VolumeState`）：配额读注册表 `HKCU\…\BitBucket\Volume\<GUID>\MaxCapacity`（MB，实测单位校准），GUID 经 `GetVolumeNameForVolumeMountPointW` 映射，未设时按卷容量 5% 估算并标注依据；用量=SID 目录 `$R*` 递归求和。残余：`NukeOnDelete=1` 分支未在真机测过（测试机全卷 Nuke=0） |
| `guard.ps1` 是否已在本机真实缓存路径上跑过 `-Apply` | **未执行**。本会话只跑了 `_test_guard.ps1`（其断言建在 `%TEMP%` 自造目录与 junction 上），真实删除路径未验证 |
| TOCTOU 在 PowerShell 侧的窗口大小 | 未量化。仅能确认"无同句柄能力"（2.5） |
| `Strings.zh-Hans.resx` 与 strings.json 是否逐字一致 | 已核**键数**一致（strings.json 264 键、`Strings.zh-Hans.resx` 264 个 `<data>`、`Strings.resx` 264、`S.g.cs` 264 个属性），**未**逐条比对文本值。权威源是 `strings.json`（`Localization/README.md:3-8`："Every user-facing string lives in `strings.json` … The generated files come out of it"） |
