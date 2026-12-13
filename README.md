# disk-space-review

> 一套让 AI agent 代你做 Windows 磁盘清理时**仍然由你决策**的纪律与脚本。
> 扫描 → 逐项解释 → 你复核 → 才动手；删除一律送回收站，且先证明回收站真的可用。

## ⚠️ 与同名产品的关系（请先读这段）

本项目名**刻意不含 "Roomy"**。微软商店与 winget 中至少有三款都叫 Roomy、都做磁盘清理的
独立产品，彼此无关：

| 产品 | 开发者 | 许可 |
|---|---|---|
| Roomy – Free Up Space | krezio | MIT（本项目的**方法论来源**） |
| Roomy（roomy-62r.pages.dev） | Keethesh Mootoosamy | Proprietary |
| Roomy: Disk Cleaner and Mapper | PaperKite | 商业 |

krezio 官方 README 明确写着：*"If a video, blog or download site links to Roomy anywhere
else, don't run that file."* —— 因此我们不可能也不应该以任何名义让人误认本项目是上述作品
之一。本项目**不是**任何一款的重制、复刻或替代品，只是借鉴其公开的设计理念，并以 agent 的
方式执行。详见 [NOTICE](NOTICE)。

## 免责

本工具会检查文件系统，并可能把文件移入回收站。它**不能替代你的判断**。执行删除前必须
完整阅读它生成的复核清单。请先在非生产机器、且**无文件沙箱限制**的终端里验证行为
（原因见下节）。本项目按 MIT 提供，无任何形式的质量担保。

## 这个项目最值得看的一条发现

**在文件沙箱受限的环境里，"送回收站"会被静默降级为永久删除——而 API 返回成功。**

同一台机器、同一段 P/Invoke 的实测对照：

```
沙箱内   SHFileOperationW(FOF_ALLOWUNDO) ret=0x00000000  源文件消失=True   $Recycle.Bin 条目 363→363
沙箱外   SHFileOperationW(FOF_ALLOWUNDO) ret=0x00000000  源文件消失=True   $Recycle.Bin 条目 337→339  (+$I/$R)
```

沙箱拦掉了 `$Recycle.Bin` 的写入，shell 便直接删文件，**却照常返回 S_OK**。任何只看返回码
或只看"文件是否消失"的实现，都会把一次永久删除记成一次可恢复操作。

因此 `clean.ps1` 在执行**任何**删除前强制跑一次**回收能力探针**：自造一个文件、真调回收 API、
比对物理 SID 目录的条目增量；无增量即判定环境降级，整批拒绝并以退出码 4 结束。

附带两条同环境实测事实，都会坑住想当然的实现：
- `SHQueryRecycleBinW` 返回 `0x80070005` 不可用 → 配额只能读
  `HKLM\...\Explorer\BitBucket\Volume\<GUID>\MaxCapacity`，未设则按卷容量 5% 估算并标注依据。
- `Shell.Application` 的回收站视图与物理目录计数严重不符（实测 `1` vs `333`）→ 验证不得依赖 COM。

## 设计

**三段式**：① 空间在哪 → ② 这是什么 → ③ 接下来复核什么。没有 ② 的清单不算完成 ①。

**四分法档位**（上游真值只有 `Safe/Review` 两档；本实现落盘 `Safe/Check/Keep` 三档，
四档中的 "Rebuilds itself" 只是解释口径——包管理缓存一律 Check 不预选，见 SKILL.md 决策注）：

| 对用户说 | 含义 |
|---|---|
| Safe | 能指认出处且程序自动重建 |
| Rebuilds itself | 删后靠一次安装/拉取复原 |
| Check first | 属用户数据、判据含启发式、**或置信度不足** |
| Keep | 系统依赖或需专用工具，**永不进删除清单**，只给官方路径 |

**双层硬拒绝**（`guard.ps1`，39 项样本断言 + 67 项属性测试）：

- Tier A（仅禁目录本体，子条目可清）：`%USERPROFILE%`、`C:\Users`、`%LOCALAPPDATA%`、
  `%APPDATA%`、`%PROGRAMDATA%`、`Downloads`
- Tier B（本体与整棵子树皆拒）：`C:\Windows`、`System32`、`Program Files`、`(x86)`、
  `ProgramData\Package Cache`、`C:\Users\Public`、`OneDrive`、`Documents`、`Desktop`、
  `Pictures`、`Videos`、`Music`
- 无条件拒绝：盘符根、UNC、`pagefile.sys`、`hiberfil.sys`、以及**路径链上任意一层**名为
  `.net` 的目录（单文件 .NET 应用正从中加载文件，上游 CHANGELOG 0.1.7 记录这条是为修
  issue #10/#13 的真实崩溃）

分层是本质而非细节：AppData 与 `C:\Users` 既是保护对象，又是**所有缓存条目的父根**；
一律做子树封锁会让 `%LOCALAPPDATA%\pip\Cache` 之类全部误杀，工具直接失去意义。

另含三层链接防护（枚举跳过 `ReparsePoint` → 祖先链逐层检查 → 删除后复查存在性）。

## 安装

本仓库的根目录**就是一个 DSH skill 目录**（`SKILL.md` 在最外层），所以下载后整包放进去即可：

```powershell
# 1) 取下来
Invoke-WebRequest -Uri 'https://codeload.github.com/year6533-create/disk-space-review/zip/refs/heads/main' -OutFile skill.zip
Expand-Archive skill.zip -DestinationPath "$env:TEMP\dsr"

# 2) 放到 skill 目录（二选一）
#   全局：所有会话可用
Move-Item "$env:TEMP\dsr\disk-space-review-main" "$env:USERPROFILE\.agents\skills\disk-space-review"
#   仅某个项目
# Move-Item "$env:TEMP\dsr\disk-space-review-main" "<项目路径>\.agents\skills\disk-space-review"
```

放好后**新开一个会话**即可被自动发现（无需重启整个应用）。也可以 `git clone` 后手动拷贝目录。

⚠️ 两个必须知道的运行前提：

- **执行 `-Apply` 必须在没有文件沙箱限制的终端里**。在 agent 沙箱内，回收站元数据写不进去，
  `clean.ps1` 的探针会检测到"回收被静默降级为永久删除"并以退出码 4 拒绝整批操作——**这是保护，
  不是故障**。演练（不带 `-Apply`）在任何环境都能正常跑。
- 脚本按 **Windows PowerShell 5.1** 编写并测试，全部文件为 **UTF-8 with BOM**。若你的环境是
  PowerShell 7+，脚本未经验证，请先在测试目录上演练。

## 用法

```powershell
# ① 只读扫描，产出可复核清单
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\scan.ps1 -Out stage.json

# ② 演练：完整列出条目/体积/绝对路径/理由，零删除
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\clean.ps1 -Stage stage.json -Select temp,browser

# ③ 执行：必须显式 -Apply，且必须先跑过 ② 生成 confirmed 指纹
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\clean.ps1 -Stage stage.json -Select temp,browser -Apply

# 可选：重复文件（三级收敛）与已装应用（实测体积 vs 安装器自报）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\dupes.ps1 -Path "D:\Downloads" -MinSize 50 -Groups
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\apps.ps1 -Top 20

# 回归与属性测试（改脚本后的验收线；-Quick 跳过子进程类用例）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\_test_props.ps1 [-Seed 20261213] [-Quick] [-Only B01,B12]
```

退出码：`0` 正常 ｜ `1` 用法错误 ｜ `2` 账上有 Failed ｜ `4` **环境不支持回收站，全批拒绝**。
（SKILL.md 曾把探针拒绝写成"退出码 3"——已按代码统一为 4。）

分账刻意不合并：`Recycled / Skipped / Denied / HardDenied / Failed` 五个互斥桶各自单列（属性测试断言
五桶和==条目数），回收字节**不计入 Freed**，并另给一套"卷空闲前后实测差值"——两套口径并列不互相替代。
本工具没有硬删路径，所以不设"真删除文件数"字段（旧版 `Files` 恒 0，是死账目，已删）。

## 已验证 / 未验证

**已验证环境**：Windows 11 x64 · Windows PowerShell **5.1**（非 pwsh 7）· 回收站已启用 ·
`FullLanguage` 模式。回归测试全绿：`_test_guard.ps1` 39/39、`_test_dupes.ps1` 26/26、
`_test_clean.ps1` 66–67/66（分支计数随环境走：回收可用=真回收全账）、
**新增** `_test_props.ps1` 67/67（双种子复跑）。

**2026-12-13 优化轮修掉的实现级反例**（详见报告与 `_test_props.ps1` 对应编号）：

- **护栏曾被裸盘符绕过**（B18）：`Get-NormPath` 按进程 CWD 展开 `C:`，CWD 落在非禁区时整条护栏放行；
  现 Test-PathGuard 硬拒一切非"盘符绝对路径"，clean 条目指纹改钉归一化绝对路径。
- **temp 类年龄闸漏了目录**（B19）：旧目录里的当天新文件会随目录整体回收，违背"仅清超过一天"承诺；
  现对 temp 目录做子树探测，含一天内文件即整目录跳过并进账（YoungDirs）。
- **`Rebuilds` 幽灵档位**（I 组）：文档承诺四档默选、代码从不产出该档——文档已迁就实现。
- **`Files` 死账目**、`Get-NormPath` 零效分支、三份 `Get-Prop` 重复：删。
- **测试自身污染用户目录**（B20）：禁区演示目录不再在 Documents 里留目录壳；
  **测试把环境当恒真**（B21）：探针注入用例不再要求在正常终端里"观察=失败"。
- 真实回收成功路径（`$I` 元数据证实、消失复查）已于 2026-12-13 在沙箱外完整跑通并入 `_test_clean` 断言。

**以下项未验证，请勿当作已支持**：
- `SHEmptyRecycleBinW` 的**成功**路径（设计上不在真实机器上试，避免销毁用户待恢复文件）
- `NukeOnDelete=1` 卷的拒绝分支（测试机全卷 Nuke=0）
- 硬链接场景（PS 5.1 下无法可靠判定，**同内容多硬链接会被误判为重复，且删一条不会释放空间**）
- 符号链接与 UNC 根（仅测过 junction）；超长路径（>260 字符）
- 其他用户配置文件的保护：护栏集合取自**当前用户**特殊文件夹，`C:\Users\<他人>\Documents` 不在禁区（按单用户工具设计）
- PowerShell 7+、Windows 10 及更早版本、非 UTF-8 控制台

## 已知边界

- **必须在非受限沙箱里执行 `-Apply`**，否则探针会以退出码 4 拒绝（这是特性，不是 bug）。
  需要永久删除时，请把决定权交回用户，本工具不提供该路径。
- 卸载应用**不属于**安全释放空间的操作：`apps.ps1` 只列清单，建议路径交还系统设置或包管理器，
  绝不代为执行卸载。
- 判据大量依赖时间/尺寸阈值等启发式（如"卸载残留"需 ≥50 MiB 且 90 天未变动，名称匹配是
  双向子串、倾向保留），**可能判错**——所以它们一律是 `Check first`，永不默认勾选。
- 上游把系统更新残留、`MEMORY.DMP` 等放在"安全档、默认勾选、不弹确认"位置；本项目
  **有意不继承**该设计，全部降级为需显式确认。

## 许可

MIT，见 [LICENSE](LICENSE)。来源、引用范围与同名产品澄清见 [NOTICE](NOTICE)。
