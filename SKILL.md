---
name: disk-space-review
description: Windows 磁盘空间「复核式清理」。扫描并解释占用，按可再生性分档，产出用户可复核的清单后才执行删除；一律送回收站并先查配额，绝不跑宽泛的一键清理。当用户抱怨 C 盘满/空间不足、问"这个文件夹是什么能不能删"、要找大文件或重复文件、或要求清理缓存残留时使用。
whenToUse: 用户提到 C 盘满了、释放空间、清理缓存/临时文件/卸载残留、某个 AppData 目录是什么、重复文件占地方，或让你"看看能删点什么"时加载。纯查资料（如问 Windows 功能）不要加载。
metadata:
  version: "1.1"
  provenance: krezio/roomy 0.1.8.0 (MIT) 源码审计 + REA 二进制取证；部分工作区设计源自 roomy-62r.pages.dev 的可观察行为
---

# disk-space-review

一台机器上"能删多少"从来不是难题，**难的是判断什么不该删、以及让用户的知情同意真正发生**。
本 skill 不制造焦虑，也不代用户做决定。

## 何时该说"不用清理"

先读盘。若剩余空间充裕（≥ 总容量 30% 或 ≥ 100 GB），**直接回答"本机不紧张，不值得动"**，
并指出真正的大头在哪。网上教程热衷的 `SoftwareDistribution`、回收站、`Windows\Temp`
在多数维护良好的机器上合计不足 1 GB —— 报这些数字时要照实说，不要用来充数。

判据顺序永远是：**这台机器实际的占用结构 > 通用教程的清单**。

## 三段式，按序回答，不许跳步

| 段 | 回答的问题 | 工具 |
|---|---|---|
| ① | 空间在哪？ | `scripts/scan.ps1` —— 13 类实测体积 + 年龄维度 + 快照对比 |
| ② | 这是什么？ | `references/classifier.md` —— 逐条给「是什么 / 为何在此 / 删了会怎样」 |
| ③ | 接下来复核什么？ | `scripts/clean.ps1 -Stage` → 用户过目 → `-Apply` |

**没有 ② 的清单不算完成 ①**。只报体积不解释，是把决策成本丢回给用户。

## 分档：代码真值三档（Safe/Check/Keep），对用户说四档

二进制实证（`Roomy.dll`，MVID `41b383bc-…`）：上游 `Roomy.Core.Safety = { Safe=0, Review=1 }`，**只有两个值**；
本实现落盘三档 `Safe / Check / Keep`（`_test_props` I 组静态钉值域，禁现幽灵档）。对外话术用四分法。
2026-12-13 决策（文档迁就实现）：**"Rebuilds itself" 只是解释口径**——包管理缓存的重建代价随环境
差异太大（本机实测 npm 缓存缓在别的卷），一律落 `Check`+不预选；解释可说"它能重新拉取"，
但不得因此把它描绘成默认可删：

| 对用户说 | 成立条件 | 可否自动进入清单 |
|---|---|---|
| **Safe** | 能明确指认出处，且删后由程序自动重建（浏览器/应用/GPU 缓存） | 可，默认勾选 |
| **Rebuilds itself** | 删后靠一次安装/拉取复原（`npm-cache`、`pip Cache`、`NuGet v3-cache`） | 落盘为 **Check 不预选**（见上） |
| **Check first** | 属用户数据、或判据含时间/尺寸启发式、或**任何置信度不足** | 否，必须用户逐项确认 |
| **Keep** | 系统运行依赖，或需专用工具才能安全处理 | **永不进删除清单**，只给官方路径 |

⚠️ **置信度不足时必须降级为 Check first，不得伪装成安全。**
可逐字引用的上游等价物只有这两处（我核过 krezio 全部 264 键，**没有**"我不太确定"类文案）：
`CacheFinderTests.cs:33` —— *"A lone \"cache\" with no Chromium layout around it could be logins or game data."*；
`LeftoverFinder.cs:86` —— *"too short to judge, so never suggest it"*。
另一款同名产品（roomy-62r.pages.dev 的 Roomy，Proprietary）官网确有
*"I'm not fully sure — the folder name is generic."* 这类表述，但它**不是 krezio 的话**，引用时必须注明来源，
不得写成"上游自陈"。

## 硬拒绝清单（双层：SKILL 约束 + 脚本 guard）

护栏分两层（`guard.ps1` 已实现并实测 39 项样本断言 + 67 项属性测试 `_test_props.ps1`），**这个区分是本质而非细节**：
`%LOCALAPPDATA%`、`%APPDATA%`、`%USERPROFILE%`、`C:\Users`、`%PROGRAMDATA%` 既是保护对象，
又是**所有缓存条目的父根**——若一律做子树封锁，`%LOCALAPPDATA%\pip\Cache` 这类会被全部误杀，
skill 直接失去意义（上游 `FileOps.cs:175` 只做精确等值比对，正是为此）。

**Tier A｜本体禁止整体抹除，其下子条目可清理**：
`%USERPROFILE%`、`C:\Users`、`%LOCALAPPDATA%`、`%APPDATA%`、`%PROGRAMDATA%`、`Downloads`

**Tier B｜本体与整棵子树一律拒绝**：
`C:\Windows`、`C:\Windows\System32`（含上游漏掉的 `System32\config` 这类子树）、
`C:\Program Files`、`C:\Program Files (x86)`、`C:\ProgramData\Package Cache`（具名禁区：MSI/MSP，
删了影响软件修复与卸载）、`C:\Users\Public`、`%USERPROFILE%\OneDrive`、
`Documents`、`Desktop`、`Pictures`、`Videos`、`Music`

**无条件拒绝**：

- **一切非绝对路径输入**（相对路径、裸盘符 `C:`）——护栏判定必须是输入的纯函数。实测反例（2026-12-13）：
  `GetFullPath` 对裸盘符按**进程 CWD** 展开，CWD 落在非禁区时 `C:` 直接过闸；`clean.ps1` 的条目指纹
  同样存归一化绝对路径，防演练/执行两进程按各自 CWD 解释同一字符串。
- 任何盘符根（`C:\` 等）与长度 ≤3 的路径；**UNC 路径**（`\\server\share` 长度 >3，上游那条魔数规则挡不住）
- `pagefile.sys`、`hiberfil.sys`（后者只允许 `powercfg /hibernate off`，且须说明会连带关掉快速启动）
- **路径链上任意一层**名为 `.net` 的目录（不是只看末级名）——单文件 .NET 应用正从中加载文件，
  删除会写坏**正在运行的程序本身**；上游 CHANGELOG 0.1.7 记录这条正是为修 issue #10/#13 的崩溃而加

**上游没有、本 skill 补的三条**：Tier B 的子树语义（上游精确匹配连 `System32\config` 都不拦）、
OneDrive（上游 grep `OneDrive` 仅命中演示数据）、`C:\Users\Public` 与 UNC。

## 执行契约

1. **两段式，硬边界**。扫描阶段全程只读，不得有任何删除调用。删除只有一个入口：`clean.ps1 -Apply`，
   且它要求存在由 `-Stage` 生成、且**内容未变**的清单文件。
2. **一律送回收站，不提供 `--force`、不提供永久删除**。上游默认硬删（`RecycleDownloads=false`），
   本 skill **有意不继承**该默认：agent 没有复选框，用户勾选不可见，硬删等于无监督删除。
3. **回收站三重闸门**。上游二进制实证其回收走古老的 `SHFileOperation`（`il_only: true`，无 `IFileOperation`），
   超配额或该卷无回收站时会弹**模态确认框**挂死无人值守进程（上游 `RecycleTests.cs:19-20` 自陈并因此跳过 CI）。
   本机实测还追加两条硬事实，处置已写进 `clean.ps1`：
   - **`SHQueryRecycleBinW` 本机返回 `0x80070005`，不可用** → 配额改读
     `HKLM\...\Explorer\BitBucket\Volume\<GUID>\MaxCapacity`（单位 MB，实测校准），
     未设自定义时按卷容量 5% 估算并**在报告里如实标注依据**；当前用量走物理 SID 目录实测求和。
   - **`NukeOnDelete=1` 的卷必须整体拒绝**：那种"回收"按定义就是永久删除。
   超限条目 → 记 `Skipped` 并报完整数字与依据，**不再触碰该调用**。

3.5 **回收能力探针（apply 前强制，本 skill 最关键的一条防护）**。
   本机实测：在文件沙箱受限的环境（如 DSH `workspace-write`）里，`SHFileOperationW` 带
   `FOF_ALLOWUNDO` 会**返回 `0x00000000` 成功、源文件确实消失，但 `C:\$Recycle.Bin\<SID>` 不新增
   `$I/$R`**——回收被**静默降级为永久删除**。同一段 P/Invoke 在沙箱外则正常生成 `$I/$R`。
    因此**返回码与"文件消失"两项都不足以证明进了回收站**。`clean.ps1` 在执行任何删除前，
    必须先用一个探针文件实测：回收后比对物理回收站条目数；无新增即判定环境降级，
    **拒绝全部删除并以退出码 4 终止**（与 README/代码一致；本文曾误写为 3），提示改到无文件沙箱限制的终端执行。
   另注：`Shell.Application` 的 `Namespace(10)` 在本机与物理目录严重不符（实测 1 vs 333），
   **任何回收验证都不得依赖 COM 视图**，只能比对物理 `$Recycle.Bin\<SID>`。
4. **占用中的文件跳过、不强制**；只读属性不构成豁免（上游 `IGNORE_READONLY_ATTRIBUTE`）。
5. **删目录 = 清内容、留目录本体**；空子目录自底向上收，**root 永不删**。
6. **绝不跟随 junction / symlink**：枚举跳过 `ReparsePoint`，删除前对**祖先链逐层 `Get-Item` 查链接属性**，
   任一层是链接即整条拒绝。与上游的差异必须如实说：上游用"同一文件句柄先验后删"
   （`GetFinalPathNameByHandleW` + `FileDispositionInfoEx`）从根上消灭 TOCTOU；**PS 侧无等价能力**，
   本 skill 的检查与删除之间存在理论窗口（详见 `references/guards.md` §2.5）——
   对用户不得声称"与上游同样抗 TOCTOU"。
7. **成功以文件系统复查为准**，不信 API 返回值：回收后确认目标确实消失、且回收站新增 `$I` 元数据双关才计入。
8. **分账诚实**：`已回收 / 已跳过 / 被拒 / 系统硬拒 / 失败` 五个互斥桶分别报（`_test_props` B03 断言五桶和==条目数）；
   **回收的字节不计入已释放**
   （空间要等清空回收站才真正回来，这句话必须说）。另附卷空闲前后实测差值，两套口径并列不互相替代。

## 提权与降级

- 默认不提权。需要管理员的只有系统缓存类：**整块标记为"当前权限看不见"并停下问用户**，
  不得半测、不得猜。上游靠 `Blocked=true` + 不列出条目来保证汇总数字不掺假，照做。
- `MEMORY.DMP`、`SoftwareDistribution\Download`、`WER` 等：上游把它们放在 **Safe 档、默认勾选、不弹确认**
  （`Scanner.cs:264-269`，除 `Windows\Temp` 外**没有 minAge 闸门**）。这是本 skill **明确不继承**的设计——
  一律降级 **Check first**。蓝屏转储可能是用户当下唯一的问题证据。

## 话术（`references/voice.md`）

对用户解释每个条目必须含三要素：**是什么 / 为何还留在这儿 / 删了会怎样 + 怎么复原**。

- **评价词后面必须紧跟机制**。上游并非零形容词（实测 `放心` 出现 2 处：`HeroSubtitle`、`CatShadersDesc`），
  但两处都立刻给出可验证的理由——`CatShadersDesc` 是"可以放心清理。**游戏会自动重建**，只是下次启动初期可能稍有卡顿"。
  所以标准不是"禁用形容词"，而是：**没有机制支撑的评价词一律删掉**。
- **零恐吓**：禁用"危险/严重/务必/千万/一键/加速/优化/垃圾/爆满/告急/绝对/100%"。
  上游实测：感叹号（`!` 与 `！`）各仅 1 处，用在 `CopiedToast`「已复制！」；问号各 3 处，全是确认框标题；
  `垃圾/危险/风险/严重/务必/一键/加速/爆满` 等 0 命中。**本 skill 自己的输出按感叹号 0 处执行。**
- 数字上**不合并口径**：`可安全清理` 与 `需你判断` 必须分开报（见执行契约 8）。
- 风险写成**可验证的后果**："快速启动也会随之关闭"，而不是"可能有风险"。
- 每条负面说明后面**必须给出口**："随时可在设置里重新开启"。
- 中文用词固定：`残留`（不用"垃圾"）、`缓存`、`永久删除`（不用"彻底删除"）、
  `登录状态不受影响`；人称一律"你"，不用"您"。

## 明确不要做

- 不代用户跑"一键清理"，不自动清空回收站来凑数。
- 不卸载软件、不删游戏、不动 `Windows.old`：交给厂商卸载器与 Windows 自己的入口，并给出**逐字的系统路径**。
- 不写"已为你释放 X GB"除非那是实测差值。
- 不承诺"可撤销"。可恢复性只有一条：回收站，且清空即失效。

## 来源与可信度边界

| 内容 | 来源 | 可信度 |
|---|---|---|
| 13 类路径模板、阈值、档位、护栏 | `krezio/roomy` **main 分支源码**（MIT） | 高；已用 REA 对 `0.1.8.0` 二进制抽样核对，枚举/动作/P/Invoke 全一致 |
| `DiskLabel` 虚拟磁盘识别 | **仅 main 分支，属 `## Unreleased`** | ❌ **本机 0.1.8.0 无此类型**（`raw-occurrences=0`）。本 skill 自行实现，**不得声称为逆向所得** |
| Duplicates / Applications 工作区（`dupes.ps1`/`apps.ps1`） | **另一款同名产品 roomy-62r.pages.dev 的可观察行为** | ⚠️ 设计参考，**非 krezio 实现**；krezio 代码里没有去重功能 |
| 界面中文文案 | `strings.json`（main） | 高，264 键中英零偏差。**不要用 `ldstr` 代替**——REA 报 `user_strings: partial`，10 处 `#US` 终端标志不合 ECMA-335 |
| 默认恢复策略 | 二进制与 README 一致：上游默认**硬删** | 已确认，本 skill 有意改为一律回收站 |
