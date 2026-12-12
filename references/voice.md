# 面向用户的话术规范（中文）

**权威源**：`src/Roomy/Localization/strings.json` —— 264 键，零重复键，`zh-Hans` 字段无缺失、无空值（本会话实测统计）。
`Localization/README.md:3-8` 逐字："Every user-facing string lives in `strings.json` … The generated files come out of it"；
`Loc.cs:7-8` 逐字："The English text is the source of truth"。已核 `Strings.zh-Hans.resx`、`Strings.resx`、`S.g.cs` 三者条目数同为 **264**（未逐条比对文本值）。

本文所有引号内中英均为**逐字摘录**并注键名；照抄时连标点一起，不得改写。
标注 **【归纳】** 的是我的规则提炼或示例，文案里没有原话。

---

## 〇、总则：把决策权交回去，但要先把信息交够

上游把这件事写进了产品定义：

> `README.md:39` — "it tells you **what** each thing is, **why** it's there and **whether it's safe**
> before you touch anything."

对应到本 skill：**没有三要素的条目不算解释过**（SKILL.md 三段式的第 ② 段）。
话术的目标不是让用户放心，而是让用户**能自己判断**。

两条底色，逐字可查：

| 键名 | en | zh-Hans |
|---|---|---|
| `ScanHint` | Takes a few seconds. Nothing gets deleted until you say so. | 只需几秒钟。未经你同意，不会删除任何内容。 |
| `WeeklyCacheHint` | … You review and choose what to delete. | ……删不删、删什么，都由你来定。 |

---

## 一、解释一个条目的必备三要素

**是什么 / 为何还留在这儿 / 删了会怎样 + 怎么复原。** 缺任何一项就重写。

上游 13 类的类目说明是这个结构最集中的样本（逐字）：

| 键名 | en（逐字） | zh-Hans（逐字） |
|---|---|---|
| `CatAppsDesc` | Cached data from Discord, VS Code, Slack and friends. They rebuild it on their own when needed. | Discord、VS Code、Slack 等应用的缓存数据。需要时它们会自动重建。 |
| `CatBrowserDesc` | Saved copies of websites. You stay logged in. Sites may just load a little slower the first time. | 网站的本地副本。登录状态不受影响，只是部分网站首次打开可能略慢。 |
| `CatShadersDesc` | Game graphics your GPU pre-built. Safe to clear. Games rebuild it, but the next launch may stutter a bit. | 显卡预先编译好的游戏画面数据，可以放心清理。游戏会自动重建，只是下次启动初期可能稍有卡顿。 |
| `CatLeftoversDesc` | Folders in AppData that don't match anything installed and haven't changed in 3+ months. Check each one: some apps leave saves or settings behind on purpose. | AppData 中与任何已安装程序都不匹配、且 3 个月以上未变动的文件夹。请逐一确认：有些应用会特意留下存档或设置。 |
| `CatTempDesc` | Leftovers apps create while they work and forget to clean up. Only files older than a day. | 应用工作时产生却忘记清理的残留。仅清理超过一天的文件。 |
| `CatCrashDesc` | Reports Windows saves whenever an app crashes. Only useful to developers. | 应用崩溃时 Windows 保存的报告，只有开发者用得上。 |
| `CatWindowsDesc` | Update files Windows already installed but keeps around just in case, plus Windows' own temp files. | Windows 已安装却仍备用保留的更新文件，以及 Windows 自身的临时文件。 |
| `CatInstallersDesc` | Setup files in your Downloads you've most likely already run. Only ones older than a week. | 「下载」文件夹里很可能早已运行过的安装程序。仅清理超过一周的文件。 |
| `CatDownloadsDesc` | Large files in your Downloads you haven't touched in over a month: old videos, ISOs, zips. | 「下载」文件夹里超过一个月未动过的大文件：旧视频、ISO 镜像、压缩包等。 |
| `CatGamesDesc` | Steam games you haven't opened in 2+ months. Uninstall through Steam. You can always reinstall. | 超过两个月未启动的 Steam 游戏。请通过 Steam 卸载，随时可以重新安装。 |
| `CatWinOldDesc` | A backup of your old Windows from the last big update. You only need it if you want to roll back. | 上次大版本更新留下的旧 Windows 备份。只有想回退系统时才需要它。 |
| `CatHibernationDesc` | A hidden file as big as your memory that Windows keeps for hibernation and Fast Startup. If you never hibernate, turning it off gives the space back. | Windows 为休眠和快速启动保留的隐藏文件，大小与内存相当。如果你从不使用休眠，关闭它即可收回这部分空间。 |
| `CatRecycleDesc` | Stuff you already deleted. It still takes up space until the bin is emptied. | 你已经删除的内容。清空回收站之前，它们仍占用着空间。 |

**拆解范例【归纳】** —— 以 `CatLeftoversDesc` 一句四件事：

1. 是什么："AppData 中与任何已安装程序都不匹配的文件夹"（说判据，不说"垃圾文件"）；
2. 为何留在这儿 / 凭什么判定："3 个月以上未变动"（把阈值亮出来，用户可自行复核）；
3. 反面后果 + 不确定性："请逐一确认：有些应用会特意留下存档或设置"；
4. 决策归属：配合 `BadgeYourCall`「自行决定」使用。

`CatHibernationDesc` 同样是三段式的教科书：是什么（隐藏文件）→ 为何在此（Windows 为休眠与快速启动保留）→
体积锚点（「大小与内存相当」）+ 后果与出口（「关闭它即可收回这部分空间」，出口见 `HibernationHint`）。

**缺要素的反面写法【归纳示例，上游文案里没有】**：
「AppData 里的无用残留，建议清理」—— 没说什么判定的、没说什么可能有存档、没给决策依据，属于未通过。

---

## 二、用机制替代形容词

规则：**先给机制，形容词只能跟在机制后面，不能单独成立。**

| 说法 | 判定 | 依据 |
|---|---|---|
| 「需要时它们会自动重建」（`CatAppsDesc` zh） | ✅ 机制 | 说了"谁"来重建 |
| 「缓存则始终直接删除，因为应用会自动重建。」（`RecycleDownloadsHint` zh） | ✅ 机制+取舍 | 连"为什么缓存可以硬删"都解释了 |
| 「游戏会自动重建，只是下次启动初期可能稍有卡顿。」（`CatShadersDesc` zh） | ✅ 机制+代价 | 不隐瞒副作用 |
| 「登录状态不受影响」（`CatBrowserDesc` zh） | ✅ 可验证 | 不是承诺而是白名单事实：`Scanner.cs:157-173` 只产出 `ShaderCache`/`GrShaderCache`/`GraphiteDawnCache`/`Cache`/`Code Cache`/`GPUCache` 六类路径；本会话 grep 全 `src/Roomy`，`Cookies`、`Login Data`、`Bookmarks`、`peanuts`、`signon` **零命中**（`History` 仅出现在 `LeftoverFinder.cs:24` 的**排除**白名单里，含义相反） |
| 「绝对安全」「放心删」「100% 无风险」 | ❌ 禁用 | strings.json 全 264 键：`absolutely`、`totally`、`guarantee`、`保证`、`100%` 命中数均为 **0**（实测） |

**如实说明一处【归纳】**：上游并非完全不用形容词。`CatShadersDesc` 里有「可以放心清理」，
`HeroSubtitle` 里有「哪些可以放心删除」——「放心」全库 2 处。但两处都**紧跟机制**
（「游戏会自动重建…」「用大白话告诉你…」）。所以本 skill 的标准不是"禁止一切评价词"，
而是**每个评价词后面必须有支撑它的机制**。仅统计上"形容词必须成对出现机制"这一点，上游 13 条类目说明里成立。

风险要写成**可验证的后果**，且负面说明后面**必须给出口**：

| 键名 | en | zh-Hans |
|---|---|---|
| `HibernationHint` | Asks for admin once. Fast Startup turns off too. You can turn it back on in Settings. | 需要一次管理员权限。快速启动也会随之关闭。可随时在设置中重新开启。 |
| `HibernationOff` | Hibernation is off. Freed {0}. You can turn it back on in Settings. | 已关闭休眠，释放了 {0}。可在设置中重新开启。 |
| `HibernationUnchanged` | Hibernation wasn't changed. | 休眠设置未更改。 |
| `Games` 出口 | （`CatGamesDesc`）You can always reinstall. | 随时可以重新安装。 |

`HibernationUnchanged` 值得单独学：动作没生效时说的是「休眠设置未更改」，而不是"失败"或含糊带过
—— 对应 SKILL.md 执行契约里"执行后复查 `!IsOn`，未生效不得报成功"。

---

## 三、不确定性表达词表（照抄级别）

**原则：判定是启发式，就要在文案里露出启发式的样子。** 代码侧对应的是
`LeftoverFinder.cs:86` `// too short to judge, so never suggest it` 与
`CacheFinderTests.cs:33` `// A lone "cache" with no Chromium layout around it could be logins or game data.`

| 场景 | 键名 | 逐字 | 用法【归纳】 |
|---|---|---|---|
| 概率判断，不打包票 | `CatInstallersDesc` | en: "Setup files in your Downloads you've **most likely** already run." ／ zh:「「下载」文件夹里**很可能**早已运行过的安装程序。」 | 说"很可能已运行过"，不说"你肯定用完了" |
| 要求用户逐项过目，并给出不放心的**理由** | `CatLeftoversDesc` | zh:「**请逐一确认：有些应用会特意留下存档或设置。**」 | 命令式只用于"请你确认"，不用于"请你删除"；且必须跟上为什么需要确认 |
| 把决定权写明 | `PlusMore` | en: "Plus {0} more that's worth a look. **That part is your call.**" ／ zh:「另有 {0} 也值得关注，**是否清理由你决定**。」 | Review 项另起一句，绝不并进"可安全清理"总数 |
| 档位徽标 | `BadgeYourCall` | en: "YOUR CALL" ／ zh:「自行决定」 | 对用户口径四分法里的 Check first / Keep 一律用这词 |
| 承认看不见 | `LockedSystemFiles` | en: "Locked system files Roomy **can't look inside**" ／ zh:「被锁定的系统文件，Roomy **无法查看其中的内容**」 | 差额不吞、不含糊、不猜 |
| 同上（类目层） | `WindowsLocksNote` | en: "Windows locks these. Restart Roomy as admin to check them." ／ zh:「这些文件被 Windows 锁定。以管理员身份重启 Roomy 即可检查。」 | 不提权就说"看不见"，不说"没有" |
| 数字带时态限定 | `FoundSuffix` | en: " you can safely clean **so far**" ／ zh:「 可安全清理」 | 英文原文有 "so far"；中文丢了这层限定 —— 本 skill 报数时**自己补上"目前"** |
| 有前提的说明 | `RunningNote` | en: "{0} is running now. Some files are locked — close it to clean everything." ／ zh:「{0} 正在运行，部分文件被锁定——关闭它才能清理干净。」 | 先说现状，再说条件与动作 |
| 跳过要解释原因 | `InUseSkippedMessage` | en: "{0} was in use by open apps, so we left it alone. Close them and scan again to grab it." ／ zh:「{0} 正被打开的应用占用，因此未作处理。关闭相关应用后重新扫描，即可将其清理。」 | 「未作处理」而非「失败」；给出下一步 |
| 扫描本身会出错 | `ScanProblem` | en: "The scan hit a problem: " ／ zh:「扫描时出现问题：」 | 报错直陈，不粉饰 |
| 状态不明要交还 | `StartupCheckHint` | en: " Check Windows Startup apps to confirm its current setting." ／ zh:「 请在 Windows 的「启动应用」中确认其当前状态。」 | 读不到就让用户去权威处确认 |
| 拒绝恐吓式表述 | `AdminLockTitle` | en: "Windows keeps some of the biggest leftovers locked." ／ zh:「一些最大的残留文件被 Windows 锁定了。」 | 描述事实，不加"严重" |
| 反向安抚 | `NoAdminWorries` | en: "No worries, Roomy keeps working without admin." ／ zh:「别担心，没有管理员权限 Roomy 也能正常工作。」 | 权限不足不是灾难 |

**"不知道"的正确说法【归纳自虚拟磁盘规则】**：
归属不明时的回答就是「我不知道这是什么，请在其管理工具里查看」（classifier.md 第二节末），
不得凭文件名猜。上游同类做法见 `CleanAlreadyHint`：「切换到「空间地图」标签页，看看空间到底被什么占用了。」——
承认自己这次没找到，并指出下一步去哪儿看。

---

## 四、不可逆操作的措辞公式

**公式（四步，缺一不可）**：
`标题一句问句` + `正文复述"你选了 N 个（量词、体积、位置）"` + `反面说明（不会进回收站）` + `主按钮写后果动词`

逐字证据链（硬删路径，`MainVM.cs:311` 的调用顺序即此顺序）：

| 位置 | 键名 | en | zh-Hans |
|---|---|---|---|
| ① 标题（问句） | `DeleteTheseForGood` | Delete these for good? | 确定要永久删除这些内容吗？ |
| ② 复述（downloads-only） | `PickedFromDownloads` | You picked {0} {1} from your Downloads ({2}). | 你从「下载」中选择了 {0} {1}（{2}）。 |
| ② 复述（混入非 Downloads） | `PickedToDelete` | You picked {0} {1} to delete ({2}). | 你选择了要删除的 {0} {1}（{2}）。 |
| ③ 反面说明 | `DeleteWarning` | They'll be deleted permanently, not moved to the Recycle Bin, so make sure you don't need them. | 这些内容将被永久删除，不会移入回收站——请确认你不再需要它们。 |
| ④ 主按钮 | `DeletePermanently` | Delete permanently | 永久删除 |

回收站路径同构（`MainVM.cs:310`）：

| 位置 | 键名 | en | zh-Hans |
|---|---|---|---|
| ① 标题 | `MoveToBinTitle` | Move these to the Recycle Bin? | 将这些文件移入回收站？ |
| ③ 反面/代价 | `MoveToBinWarning` | You can restore them from the Recycle Bin if you change your mind. **The space is freed once you empty it.** | 如果改变主意，可以随时从回收站还原这些文件。**清空回收站后，空间才会真正释放。** |
| ④ 主按钮 | `MoveToBin` | Move to Recycle Bin | 移入回收站 |
| 事后 | `RecycledMessage` | {0} went to the Recycle Bin. Empty it when you're sure, to free that space too. | {0} 已移入回收站。确定无需保留后请清空回收站，以释放这部分空间。 |

**参数与量词【归纳自 `MainVM.cs:308`】**：`Loc.Format(key, review.Count, Loc.Files(review.Count), Format.Bytes(...))`
→ `{0}` 数量、`{1}` 量词（`FilesCountOne/Few/Many` zh 均为「个文件」）、`{2}` 体积。
位置只在"确实全是 Downloads 项"时才写：`Cleaner.cs:11-17` 的注释逐字说明——
"The confirm dialog names "your Downloads" by default; once Leftovers (AppData, not Downloads) joins the mix,
that wording would be wrong, so callers need a plainer message instead."
测试亦钉住（`CleanerTests.cs:42-46`、`:53-65`），起因见 `CHANGELOG.md:14`
"Fixed: the delete confirmation said "from your Downloads" even when you'd picked something else"。
**→ 复述位置必须与内容相符**，本 skill 的 `-Apply` 前确认语同样受此约束。

**主按钮必须是后果动词，不是「确定」。**
可查的反例不存在：`MainVM.cs:429` 的签名是 `Task<bool> ConfirmAsync(string title, string body, string yes)` ——
第三个参数直接收按钮文案，三处调用（`:310`、`:311`、`:388`）传的都是
`MoveToBin` / `DeletePermanently` / `TurnOffHibernation`，即「移入回收站」「永久删除」「关闭休眠」。
本 skill 的其它问句标题：`HibernationConfirmTitle`「要关闭休眠吗？」（en: Turn off hibernation?）。

**上游没有"输入文字确认"机制（两条硬证据）：**

1. 全部 xaml 中唯一的文本输入框是设置页的阈值输入：
   `Views/SettingsWindow.xaml:133` `<TextBox x:Name="ThresholdBox" Width="58" …>`；
   同文件唯一的下拉框是检查间隔（`:136-139`，选项 `Minutes30`/`Minutes60`）。
   grep `TextBox|PasswordBox|ComboBox` 在 `src/Roomy` 的 xaml 中**仅命中 `SettingsWindow.xaml` 一个文件**。
2. `ConfirmAsync`（`MainVM.cs:429-437`）只做三件事：填标题、填正文、填主按钮文案，然后
   `ConfirmVisible = true` 等一个 `TaskCompletionSource<bool>`（`Task<bool>` 二值），**没有任何输入位**。

**→ 本 skill 不得虚构"请输入 DELETE 确认"**：上游没有这套机制，编造它等于声称不存在的保护。
agent 场景的对等物是两段式 Stage/Apply（SKILL.md 执行契约 1），不是假输入框。

---

## 五、中文用词固定表

| 规则 | 用 | 不用 | 逐字依据 |
|---|---|---|---|
| 卸载后的残留目录 | **残留** | 垃圾 | `CatLeftovers`「已卸载应用的残留文件夹」；`CatTempDesc`「应用工作时产生却忘记清理的**残留**」；`AdminLockTitle`「一些最大的**残留**文件」；全 264 键「垃圾」命中 **0** |
| 缓存 | **缓存** | 临时副本／碎片 | `CatApps`「应用缓存」、`CatBrowser`「浏览器缓存」、`ItemNpm`「npm 缓存」、`ItemPip`「pip 缓存」、`ItemNuget`「NuGet 网络缓存」 |
| 不可逆删除 | **永久删除** | 彻底删除、粉碎 | `DeletePermanently`「永久删除」；`DeleteWarning`「将被**永久删除**，不会移入回收站」 |
| 浏览器登录态 | **登录状态不受影响** | 账号安全／不会掉线 | `CatBrowserDesc`「**登录状态不受影响**，只是部分网站首次打开可能略慢。」 |
| 人称 | **你** | 您 | 全 264 键「您」命中 **0**；「你」见 `PickedFiles`「你选择了 {0} {1}」、`YouJustFreed`「你刚刚释放了」、`LowSpaceTitle`「你的 {0} 盘快满了」、`DriveNowFree`「你的 {0} 盘现在有 {1} 可用空间。」 |
| 界面自造词加「」 | 「下载」「空间地图」「扫描」「启动应用」「图片\Roomy」 | 裸写或加引号变体 | `CatInstallersDesc`「**「下载」**文件夹里…」；`CleanAlreadyHint`「切换到**「空间地图」**标签页」；`SpaceMapHint`「选择一个磁盘并点击**「扫描」**」；`StartupCheckHint`「请在 Windows 的**「启动应用」**中确认…」；`CopiedToast`「图片同时已保存到**「图片\Roomy」**」 |
| 术语保留英文 | Steam / npm / pip / NuGet / VS Code / AppData / Windows / DirectX / NVIDIA / ISO / Discord | 强译 | `ItemSteamGames`「Steam 游戏」、`ItemVsCode`「VS Code」、`CatLeftoversDesc`「AppData 中…」`[直译保留 AppData]`、`ItemDirectX`/`ItemNvidia` 原样、`CatDownloadsDesc`「ISO 镜像」 |
| 系统入口给逐字路径 | `设置 → 系统 → 存储 → 临时文件 → 以前的 Windows 安装文件` | 「去设置里找找」 | `StoragePath` 逐字 |
| 交付/归属措辞 | 「交还」「由你决定」 | 「已为你处理」 | `BadgeYourCall`「自行决定」、`PlusMore`「是否清理由你决定」 |

【归纳】表格最后两行里的"不用"列是我的规范约定，上游文案本就没有这些说法（已按词表实测为 0 命中）。

---

## 六、零恐吓审查结论（实测数据，作为 skill 硬标准）

对 `strings.json` 全部 264 键的 `en` 与 `zh-Hans` 字段做的标点与用词统计（本会话脚本实测，非印象）：

| 项 | 实测 | 明细 |
|---|---|---|
| 英文 `!` | **1 处** | 全部来自 `CopiedToast`："Copied! Paste it anywhere…" |
| 中文 `！` | **1 处** | 同键：「已复制！可粘贴到任何地方。」—— **用在"已经复制好了"这种好消息上**，不在任何删除/风险语境 |
| 英文 `?` | **3 处** | `DeleteTheseForGood`、`MoveToBinTitle`、`HibernationConfirmTitle` —— **三个都是确认框标题**（对应 `MainVM.cs:310/311/388`） |
| 中文 `？` | **3 处** | 同上三个键 |
| `垃圾`／`trash`／`junk`／`garbage`／`clutter` | **0** | — |
| `危险`／`风险`／`隐患`／`danger`／`risk`／`harmful`／`critical`／`urgent` | **0** | — |
| `严重`／`critical`／`severe` | **0** | — |
| `务必`／`must`／`千万` | **0** | — |
| `一键`／`one click`／`one-click`／`click` | **0** | （`README.md:9` 有营销句 "in one click"，但**不在应用内文案里**） |
| `加速`／`boost`／`speed up` | **0** | — |
| `保证`／`guarantee`／`绝对`／`absolutely`／`totally`／`100%` | **0** | — |
| `马上`／`秒内`／`爆满`／`告急`／`塞满`／`吃满` | **0** | 「即将」仅 1 处 = `AlmostFull`「即将装满」，属状态描述（见结论 5） |
| 「立即」 | **1 处** | `TrayScanNow` en: "Scan now" ／ zh:「立即扫描」—— **系统托盘的菜单动作标签**，不是催促用户删除 |
| 「绝」字 | **1 处** | `InUseSkipped`「正在使用的文件会被跳过，**绝**不强行删除。」—— 用于**约束自己**，不是吓用户 |
| 「放心」 | 2 处 | `HeroSubtitle`、`CatShadersDesc`；均紧跟机制（见第二章的如实说明） |
| 「点击」 | 1 处 | `SpaceMapHint`「选择一个磁盘并点击「扫描」」—— 操作指引 |
| 「占满」 | 1 处 | `HeroSubtitle`「Roomy 帮你找出**占满**电脑空间的内容」—— 描述现象，en 同为 "what's filling up your PC" |
| 「优化」 | 1 处 | `ItemDeliveryOptimization`「Delivery Optimization」的译名，属**专有名词**非营销词 |
| 「请」 | 18 处 | 其中 `CatLeftoversDesc`「请逐一确认」、`DeleteWarning`「请确认你不再需要它们」、`RecycledMessage`「请清空回收站」、`ScanProblem` 类提示语 —— **用在请用户核对，不用于催促** |

**结论与硬标准**：

1. 上游 264 键里感叹号**只有 1 个**，且不在任何风险语境 —— 本 skill 定得更严：**全篇感叹号 0 个**（SKILL.md 已写）。
2. 问号**只有 3 个**，全部是确认框标题 —— 本 skill 同规：**问句只出现在需要用户点头的地方**，其余一律陈述句。
3. 恐吓与营销词族（危险/严重/务必/千万/一键/加速/垃圾/爆满/隐患/保证）在成熟产品文案里**本来就是零**——
   这套尺度不是我的洁癖，是一个已发布应用的实测基线。写不出不带恐吓的解释，说明自己也没看懂那个条目。
4. 情绪管理用**事实**而不是**语气**：`CleanAlreadyTitle`「你的电脑已经干净得发亮 ✨」
   （en: "Your PC is already squeaky clean ✨"）—— 扫不到东西时的结论是**劝用户别删**，并给出下一步（`CleanAlreadyHint`）。
5. 状态描述一律中性：`LookingGood`「状态良好」、`GettingFull`「空间渐满」、`AlmostFull`「即将装满」
   —— 不用"爆满/告急/危险"。

---

## 七、禁止事项

| # | 禁止 | 为什么 | 应当改成（【归纳】示例） |
|---|---|---|---|
| 1 | 制造焦虑（"C 盘快爆了！"） | 全库无一处恐吓词，"爆满/告急"实测 0；连告警标题也只是 `LowSpaceTitle`「你的 {0} 盘快满了」（en: "Your {0} drive is getting full"），并紧跟 `LowSpaceBody`「仅剩 {0}。打开 Roomy 看看能清理掉什么。」 | 「C 盘剩余 12 GB（共 512 GB），主要占用是 WSL 磁盘 40 GB。」 |
| 2 | 夸大数据 | `PlusMore` 把"值得关注"与"可安全清理"分成两句；`MainVM.cs:216-217` 两个总数分开算 | 「可安全清理 2.1 GB（浏览器与应用缓存）；另有 6.4 GB 需要你逐项确认」 |
| 3 | 把 Review 项混进"可安全释放"总数 | 同上一条；`FoundSuffix` 的可清理口径只算 Safe 且未 Blocked | 两个数字**绝不**合并成一个"可释放 Y GB"（classifier.md §三） |
| 4 | 承诺可撤销 | 唯一可恢复路径是回收站，且 `MoveToBinWarning` 明说「清空回收站后，空间才会真正释放」 | 「已移入回收站，可还原；清空回收站后即不可恢复」 |
| 5 | 把"看不见"说成"没有" | `LockedSystemFiles`「无法查看其中的内容」+ `CategoryVM.cs:63` 显示 `N/A` | 「系统缓存类需要管理员权限，当前看不到，未计入合计」 |
| 6 | 用形容词代替机制 | 见第二章 | 「需要时会自动重建」而不是「绝对安全」 |
| 7 | 虚构上游没有的保护（如"输入 DELETE"） | 见第四章两条硬证据 | 说明真实机制：两段式清单 + 一律送回收站 |
| 8 | 命令用户去删 | `BadgeYourCall`「自行决定」、`WeeklyCacheHint`「删不删、删什么，都由你来定」 | 「是否清理由你决定」 |
| 9 | 给"教程数字"充数 | SKILL.md「何时该说不用清理」 | 报本机实测值，没找到就说 `EverythingFound`「能找到的都在这里了。」 |
| 10 | 「您」 | 全库 0 命中 | 「你」 |
| 11 | 感叹号 | 上游 1/264 且不在风险语境；本 skill 定 0 | 句号 |

---

## 八、报告句式（可直接套）

单条目的最小可交付格式，对应 classifier.md §三 的字段行：

```
名称 ｜ 体积 ｜ 类型 ｜ 年龄 ｜ 绝对路径 ｜ 档位 ｜ 一行理由
```

「一行理由」必须同时装下三要素，可套这个骨架【归纳】：

> `<是什么>`，`<为何留在这儿/判定阈值>`。`<删了会怎样（机制）>`，`<怎么复原>`；`<决策归属>`。

对照实例：`CatAppsDesc` + `BadgeYourCall` / `PlusMore` 的组合即上游自己的实现。

收尾分账（四量分开报，对应 SKILL.md 执行契约 8）：已释放 ／ 已跳过 ／ 已回收 ／ 文件数。
"已回收"一句必带 `MoveToBinWarning` 的后半：**「清空回收站后，空间才会真正释放。」**

---

## 九、存疑 / 未核实

| 项 | 状态 |
|---|---|
| `CatLeftoversDesc` 的「3 个月」 | 与代码 `LeftoverFinder.cs:16` 的 90 天不等价（见 guards.md D14）。**照抄文案时保留「3 个月」原样，报数时补"实测 90 天以上"**，两者并列不混用 |
| SKILL.md:46 那句「我不太确定——这个文件夹名很通用」 | strings.json 与全部测试文件中**查无此句**，属中文归纳。可逐字引用的等价物是 `CacheFinderTests.cs:33` 与 `LeftoverFinder.cs:86` 的注释（见第三章） |
| `FoundSuffix` 中文丢失 "so far" | en: " you can safely clean **so far**" ／ zh:「 可安全清理」。中文**确实**没有"目前为止"这层限定，是既有译文的取舍；本 skill 自行补"目前" |
| `PickedFromDownloads` / `PickedToDelete` 串尾空格 | 两条 zh/en 原文末尾各带一个空格（源数据如此）。照抄时保留，不必"修正" |
| 逐条比对 `Strings.zh-Hans.resx` 与 strings.json 的文本值 | **未做**。只核了条目数一致（264）；权威源按 `Localization/README.md:3-8` 是 `strings.json` |
