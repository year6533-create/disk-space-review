<#
clean.ps1 — disk-space-review 的执行入口（两段式硬边界的第二段）。

契约来源：SKILL.md「执行契约」+ 2026-12-13 与 lead 的双向实测互证。

【本机实证，决定了实现路线】
- SHFileOperationW（FO_DELETE | FOF_SILENT|NOCONFIRMATION|ALLOWUNDO|NOCONFIRMMKDIR|
  NOERRORUI|WANTNUKEWARNING = 0x4654，hwnd=0）：
  · 官方 SHFILEOPSTRUCTW 字段顺序是 hwnd,wFunc,pFrom,pTo,fFlags,fAnyOperationsAborted,
    hNameMappings,lpszProgressTitle（MSDN shellapi.h），**fFlags 排在 pTo 之后**。
    把 fFlags 放第三位会让 API 读到的标志整体错位（丢 NOCONFIRMATION → 弹模态确认框挂死；
    丢 ALLOWUNDO → 静默硬删），而调用返回正常，极难察觉。首轮"挂死 120s"即此二因叠加。
  · pFrom **和** pTo 都必须双 null 终止。MSDN Remarks 原话：单 \0 会让函数越界读内存
    直到撞上随机双 null，"可致缓冲区 overrun，并可能误删无关数据"。
  · 修正后本机实测：0x0 秒回不挂、文件消失——但在 DSH 受限会话内回收站 SID 目录
    **无新增 $I 元数据**（2026-12-13 A/B 实证，marker 方法经既有 $I 条目 5/5 自校验；
    与 lead 早前"能命中 marker"的会话观察不一致，疑为本会话沙箱拦截 $Recycle.Bin 写入
    后 shell 静默回落硬删）。
  → 因此不信返回值：**按卷**先以探针自造文件验证"回收能否真进回收站"（多盘场景不因
    系统盘失败误拦其它卷），探测不过的卷整卷拒绝（绝不无监督硬删）；通过的卷再逐路径
    核 $I 元数据后才记 Recycled。
- SHQueryRecycleBinW：C# 默认布局 int+long+long size=24 才是正确 ABI（实测 24 被 API 接受；
  Pack=4 得 size=20 反报 0x80070057 E_INVALIDARG——"改 Pack 修可用性"的说法是错的）。
  24 字节布局在本机会话内 C:/D: 返回 0x80070005(E_ACCESSDENIED)、E: 返回 0x80004005(E_FAIL)：
  环境限制，非布局问题。任何"先查回收站用量再决定"的设计不能依赖该 API。
  → 回收站**当前用量**改用文件系统实测：枚举 <卷>:\$Recycle.Bin\<SID>\ 的 $R* 条目求和
     Length。要点：$R 前缀同时覆盖文件与目录两条目，目录条目必须再递归求和；$I 的
     i64Size 对目录恒为 0（上游 Native.cs:81-89 据此计数即是 bug，会系统性低估用量）。
     SID 实测不依赖 shell 权限。这是对上游"只用 SHQueryRecycleBinW 取用量、且拿不到
     配额"的一处有意改进。运行时数值随回收站内容浮动，注释不写死样例数字。
  → 卷**配额**读注册表 HKCU\...\Explorer\BitBucket\Volume\<卷GUID>\MaxCapacity
     （REG_DWORD，单位 MB——实测校准：25179/49740 ≈ C/D 卷容量 5%）；卷 GUID 经
     GetVolumeNameForVolumeMountPointW 映射；无自定义配额时按卷容量 5% 估算并如实标注。
  → NukeOnDelete=1 的卷："回收"实为永久删除，拒绝。
- 配额预判是防弹窗挂死的唯一闸门（超配额正是上游 RecycleTests.cs:19-20 的挂死场景）：
  用量实测 + 本批预估 > 配额 → 跳过并如实报告，交用户手工处理，绝不再碰该卷。
- SHEmptyRecycleBinW(SHERB=0x7) 本机可用 → 清空条目走它；必须另带 -ConfirmEmptyRecycleBin
  （agent 层须先向用户确认：清空后回收站一切内容不可恢复）。返回 0x8000FFFF 仅在
  该卷确有 $Recycle.Bin 时按"已为空"处理，否则视为盘符无回收站 → Failed（防误判）。
- 删除成功一律以 Test-Path 复查为准，不信 API 返回值（SKILL 第 7 条）。

【两段式】
  1) 不带 -Apply：逐条复核（档位/动作/护栏/配额/卷状态/路径存在）→ 打印计划 →
     写 <stage>.confirmed.json（stage 文件 SHA256 + 条目 Path+Bytes+Action+Tier 指纹）。零删除。
  2) 带 -Apply：必须存在 confirmed，且 stage 哈希、条目指纹与复核时一致，否则拒绝。

【分账】条目三类不合并：Recycled（真回收）/ HardDenied（系统硬拒绝：0x80070005/0x80004005，
  文件未动，说明该卷回收站被禁用或沙箱不可写——单列并继续批次）/ Failed（实际失败），
  加上策略层 Denied 与 Skipped；文件数分 Files（真正腾出空间）与 RecycledFiles（进回收站）。
  回收条目不计入 Files、回收字节不计入 Freed，并明示"清空回收站后空间才真正释放"。
  另列卷空闲前后实测差值（与名义累计两套口径）。退出码 0/2/4=正常/有失败/环境不支持回收站。
#>
[CmdletBinding()]
param(
    [string]   $Stage = '',
    [switch]   $Apply,
    [string[]] $Select = @(),
    [switch]   $ConfirmEmptyRecycleBin,     # 清空回收站条目的显式开关
    [string]   $RecycleBinProbe = ''        # 测试钩子：注入假回收返回码（如 '0x80070005'），真实执行不用
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guard.ps1')

# ---------- 账本（内联 += 数组；不用 List[object]+@() 返回，环境实测会抛 ArgumentException） ----------
# 回收动作分三类，绝不合并（lead 决策 2）：
#   Recycled   = 真回收成功（消失 + $I 元数据证实，或注入模拟并带水印）
#   HardDenied = 系统硬拒绝（0x80070005/0x80004005）：文件未动，卷的回收站被禁用/沙箱不可写
#   Failed     = 实际失败（意外码、部分消失、marker 未证实等）
# Files 只计"真正删掉、腾出空间"的文件数；回收条目计入 RecycledFiles——进回收站不等于腾地方。
$script:Cnt = [pscustomobject]@{
    RecycledItems = 0; SkippedItems = 0; DeniedItems = 0; FailedItems = 0; HardDeniedItems = 0
    RecycledBytes = [long]0; EmptyBinDone = 0; Files = 0; RecycledFiles = 0; YoungFiles = 0; SimItems = 0
}
$script:Rows  = @()
$script:Notes = @()
$script:Vol   = @{}    # 盘符 -> 卷回收站状态
$script:Unexpected = $false   # S_OK 但目标未消失：返回值与副作用不一致（最高危信号）
$script:BatchFatal = $false   # 意外返回码：中止整批
$script:VolHalted = @{}       # 卷 -> $true：该卷剩余条目中止

function Add-Row {
    param([string]$Status, $Item, [string]$Detail)
    $script:Rows += [pscustomobject]@{ Status = $Status; Cat = [string](Get-PropSafe $Item 'Category'); Name = [string](Get-PropSafe $Item 'Name'); Detail = $Detail }
}
function Get-PropSafe($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    $pi = $Obj.PSObject.Properties[$Name]
    if ($null -ne $pi) { return $pi.Value }
    return $null
}
function Get-DriveFree {
    param([string]$Root)                     # 形如 'C:\'；$null=读不到，照实说
    $v = $null
    try {
        $di = New-Object System.IO.DriveInfo($Root)
        if ($di.IsReady) { $v = [long]$di.AvailableFreeSpace }
    } catch { }
    if ($null -eq $v) {
        try {
            $d = Get-PSDrive -Name ($Root.Substring(0, 1)) -ErrorAction Stop
            if ($null -ne $d.Free) { $v = [long]$d.Free }
        } catch { }
    }
    return $v
}
function Get-VolumeState {
    param([string]$Letter)                   # 'C'。缓存。汇总配额/用量/Nuke 三个事实
    $L = $Letter.ToUpper()
    if ($script:Vol.ContainsKey($L)) { return $script:Vol[$L] }
    $st = [pscustomobject]@{
        Letter = $L; GUID = ''; QuotaMB = -1; QuotaBasis = '未知'; Nuke = $false
        UsedMB = -1; UsedBasis = '未知'; BinExists = $false
    }
    try {
        if (-not ('RoomyVolQ' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class RoomyVolQ {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool GetVolumeNameForVolumeMountPointW(string mount, StringBuilder vol, int len);
}
'@
        }
        $sb = New-Object System.Text.StringBuilder 64
        if ([RoomyVolQ]::GetVolumeNameForVolumeMountPointW($L + ':\', $sb, 64)) {
            $s = $sb.ToString()
            $i = $s.IndexOf('{'); $j = $s.LastIndexOf('}')
            if ($i -ge 0 -and $j -gt $i) { $st.GUID = $s.Substring($i, $j - $i + 1) }
        }
    } catch { }
    if ($st.GUID) {
        $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\' + $st.GUID
        if (Test-Path -LiteralPath $rk) {
            $p = Get-ItemProperty -LiteralPath $rk
            $mc = Get-PropSafe $p 'MaxCapacity'; $nd = Get-PropSafe $p 'NukeOnDelete'
            if ($null -ne $nd -and [int]$nd -eq 1) {
                $st.Nuke = $true
                $st.QuotaBasis = 'NukeOnDelete=1：该卷"回收"实为永久删除'
            }
            if ($null -ne $mc) {
                $st = [pscustomobject]@{ Letter=$L; GUID=$st.GUID; QuotaMB=[long]$mc
                    QuotaBasis='注册表 MaxCapacity（MB，实测单位）'; Nuke=$st.Nuke
                    UsedMB=$st.UsedMB; UsedBasis=$st.UsedBasis; BinExists=$st.BinExists }
            }
        }
    }
    if ($st.QuotaMB -lt 0 -and -not $st.Nuke) {
        $cap = $null
        try {
            $di2 = New-Object System.IO.DriveInfo($L + ':\')
            if ($di2.IsReady) { $cap = [long]$di2.TotalSize }
        } catch { }
        if ($null -ne $cap) {
            $st = [pscustomobject]@{ Letter=$L; GUID=$st.GUID; QuotaMB=[long](0.05 * $cap / 1MB)
                QuotaBasis='未设自定义配额，按卷容量 5% 估算（系统管理值，非精确）'; Nuke=$false
                UsedMB=$st.UsedMB; UsedBasis=$st.UsedBasis; BinExists=$st.BinExists }
        }
    }
    # 回收站用量：SHQueryRecycleBin 本机不可用（0x80070005），文件系统实测 SID 目录 $R* 求和
    $sidDir = ''
    try {
        $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
        $sidDir = $L + ':\$Recycle.Bin\' + $sid
    } catch { }
    if ($sidDir -and (Test-Path -LiteralPath ($L + ':\$Recycle.Bin'))) {
        $st.BinExists = $true
        if ($sidDir -and (Test-Path -LiteralPath $sidDir)) {
            $bytes = [long]0; $cntF = 0
            foreach ($f in @(Get-ChildItem -LiteralPath $sidDir -Force -Filter '$R*' -ErrorAction SilentlyContinue)) {
                if ($f -is [System.IO.DirectoryInfo]) {
                    # 目录回收条目的体量在其内部：$I.i64Size 恒 0，必须递归求和
                    foreach ($g in @(Get-ChildItem -LiteralPath $f.FullName -Force -Recurse -File -ErrorAction SilentlyContinue)) { $bytes += $g.Length }
                    $cntF += 1
                } else {
                    $bytes += $f.Length; $cntF += 1
                }
            }
            $st = [pscustomobject]@{ Letter=$L; GUID=$st.GUID; QuotaMB=$st.QuotaMB
                QuotaBasis=$st.QuotaBasis; Nuke=$st.Nuke
                UsedMB=[long]($bytes / 1MB); UsedBasis=('SID 目录实测 ' + $cntF + ' 个 $R 文件')
                BinExists=$true }
        }
    }
    $script:Vol[$L] = $st
    return $st
}
function Write-Summary {
    param([bool]$Applied)
    Write-Output ''
    Write-Output '================ 结果分账 ================'
    foreach ($r in $script:Rows) {
        Write-Output (('  [{0,-8}] [{1}] {2} :: {3}') -f $r.Status, $r.Cat, $r.Name, $r.Detail)
    }
    $c = $script:Cnt
    Write-Output ''
    Write-Output (('条目账：Recycled={0}  Skipped={1}  Denied={2}  HardDenied={3}  Failed={4} ｜ 清空回收站={5}') -f `
        $c.RecycledItems, $c.SkippedItems, $c.DeniedItems, $c.HardDeniedItems, $c.FailedItems, $c.EmptyBinDone)
    Write-Output '（Denied=护栏按策略拒绝；HardDenied=系统硬拒绝——该卷回收站被禁用/沙箱不可写，文件未动；Failed=实际失败。三类不合并。）'
    if ($c.SimItems -gt 0) {
        Write-Output ('[注入模拟，未验证真实回收] Simulated=' + $c.SimItems + ' ——本轮回收数字是模拟判定，不代表回收站真实状态；真实执行不得带 -RecycleBinProbe。')
    }
    Write-Output ('文件账：真删除并腾出空间的文件数=' + $c.Files + ' ｜ 已回收进回收站的条目数=' + $c.RecycledFiles +
        '（回收≠腾出空间，清空回收站后 Files 才增长；temp 类一日内保留=' + $c.YoungFiles + '）')
    Write-Output ('名义累计（清单口径）：回收条目=' + (Format-Bytes $c.RecycledBytes) + ' ——不计入 Freed')
    if ($Applied) {
        Write-Output ''
        Write-Output '卷空闲实测（唯一可称为"已释放"的数字；回收只挪位置，差值≈0 是正常现象）：'
        foreach ($dl in $script:DrvLetters) {
            $b = $script:FreeBefore[$dl]; $a = $script:FreeAfter[$dl]
            if ($null -eq $b -or $null -eq $a) {
                $bs = '?'; $as = '?'
                if ($null -ne $b) { $bs = Format-Bytes $b }
                if ($null -ne $a) { $as = Format-Bytes $a }
                Write-Output ('  ' + $dl + ': ' + $bs + ' -> ' + $as + '（读取失败即如实标 ?，不编造差值）')
            } else {
                Write-Output ('  ' + $dl + ': ' + (Format-Bytes $b) + ' -> ' + (Format-Bytes $a) + ' ｜ 差值 ' + (Format-Bytes ($a - $b)))
            }
        }
        if ($c.RecycledBytes -gt 0) {
            Write-Output ''
            Write-Output '注意：以上条目是送进回收站，空间没有释放；清空回收站后空间才真正回来。'
        }
        Write-Output '（除实测差值外，任何数字都不是"已释放"承诺。）'
    } else {
        Write-Output ''
        Write-Output '演练模式：以上没有任何文件被改动。'
    }
    foreach ($n in $script:Notes) { Write-Output ('告警: ' + $n) }
    Write-Output '==========================================='
}

# ---------- 原生 API ----------
$script:Native = $false
$langMode = [string]$ExecutionContext.SessionState.LanguageMode
if ($langMode -eq 'FullLanguage') {
    try {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
// 字段顺序必须严格照 WINAPI 的 SHFILEOPSTRUCTW 原样声明：
//   hwnd, wFunc, pFrom, pTo, fFlags, fAnyOperationsAborted, hNameMappings, lpName
// 这是本文件最易写错、且写错后不会报编译错误的一处：若把 fFlags 提到 pFrom 之前，
// x64 下偏移 16 处放的是 0x4654 这个整数，而 shell32 会把该位置当作 pFrom 指针解引用
// → 访问违规 / 无返回挂死（首轮"挂死 120 秒"的真因即此，曾误诊为终止符缺失）。
// FILEOP_FLAGS 原生是 WORD，这里用 uint 占据 WORD+padding 的 4 字节，布局等价。
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct ROOMYSHFILEOPSTRUCTW {
    public IntPtr hwnd;
    public uint wFunc;
    [MarshalAs(UnmanagedType.LPWStr)] public string pFrom;
    [MarshalAs(UnmanagedType.LPWStr)] public string pTo;
    public uint fFlags;
    public int fAnyOperationsAborted;
    public IntPtr hNameMappings;
    [MarshalAs(UnmanagedType.LPWStr)] public string lpName;
}
public static class RoomyCleanNative {
    // pFrom 必须以 \0\0 结尾：C# 字符串封送会自动补一个终止符，故传入 path + "\0"。
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern int SHFileOperationW(ref ROOMYSHFILEOPSTRUCTW p);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    public static extern int SHEmptyRecycleBinW(IntPtr hwnd, string root, uint flags);
}
'@
        $script:Native = $true
    } catch {
        $script:Notes += ('Add-Type 失败：' + $_.Exception.Message + ' —— 回收与清空均拒绝执行（fail-closed，绝不退化成硬删除）。')
    }
} else {
    $script:Notes += ('当前语言模式 ' + $langMode + '：Add-Type 不可用，回收站 API 无法加载——全部删除动作拒绝执行。')
}

# ---------- 参数与门 ----------
Write-Output ''
Write-Output (('模式: {0} ｜ 删除方式: 一律送回收站（SHFileOperationW + 全静默标志 + 配额预判闸门）') -f `
    $(if ($Apply) { '执行(-Apply)' } else { '演练' }))
Write-Output ('语言模式: ' + $langMode + ' ｜ 原生 API: ' + $(if ($script:Native) { '可用' } else { '不可用（删除全部拒绝）' }))
if ([string]::IsNullOrWhiteSpace($Stage)) { throw '拒绝执行：必须用 -Stage 指定 scan.ps1 产出的清单文件。' }
if (-not (Test-Path -LiteralPath $Stage)) { throw ('拒绝执行：清单不存在：' + $Stage) }
if ($null -eq $Select -or @($Select).Count -eq 0) {
    throw '拒绝执行：必须用 -Select 显式给出要处理的 Category 或条目 Name。本工具绝不默认全选。'
}

# -File 传参时 "a,b,c" 是单个 token（实测不拆分），这里统一按逗号规范化拆分
$selList = @()
foreach ($s0 in $Select) {
    foreach ($p0 in ([string]$s0).Split(',')) {
        $t0 = $p0.Trim()
        if ($t0) { $selList += $t0 }
    }
}
if ($selList.Count -eq 0) { throw '拒绝执行：-Select 拆分后为空，请给出明确的选择词。' }
# 注入模拟模式标记（仅 'SUCCESS' 伪造"已回收"判定；不伪造任何文件系统动作——lead 决策 A）
$script:Simulated = ([string]$RecycleBinProbe -eq 'SUCCESS')
if ($RecycleBinProbe) {
    $script:Notes += ('本轮携带 -RecycleBinProbe=' + $RecycleBinProbe + ' —— 这是【测试观察用例】，不是真实运行：' +
        '回收返回码被注入伪造，账目不代表对任何用户文件的实际动作。真实执行禁止此参数。')
}
if (-not $script:Native) {
    throw '拒绝执行：回收站原生 API 不可用。本工具没有永久删除路径，也不伪造真实环境的结果——宁可不动。'
}

# ---------- 读清单 ----------
$doc = $null
try {
    $raw = Get-Content -Raw -Encoding UTF8 -LiteralPath $Stage
    $doc = $raw | ConvertFrom-Json
} catch { throw ('拒绝执行：stage.json 解析失败：' + $_.Exception.Message) }
$allItems = @(Get-PropSafe $doc 'items')
if ($allItems.Count -eq 0) { throw '拒绝执行：清单里没有 items，文件可能不是 scan.ps1 的产物。' }
$needFields = @('Category', 'Name', 'Path', 'Bytes', 'Tier', 'Action')
foreach ($i in $allItems) {
    foreach ($fn in $needFields) {
        if ($null -eq (Get-PropSafe $i $fn)) { throw ('拒绝执行：清单条目缺少字段 ' + $fn + '（疑似手工改坏）。') }
    }
}

# ---------- 选择（Category 或条目 Name 精确匹配，大小写不敏感） ----------
$selected = @()
foreach ($i in $allItems) {
    $cat = [string](Get-PropSafe $i 'Category'); $nm = [string](Get-PropSafe $i 'Name')
    $m = $false
    foreach ($s in $selList) {
        if ([string]::Equals($cat, [string]$s, [StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($nm, [string]$s, [StringComparison]::OrdinalIgnoreCase)) { $m = $true }
    }
    if ($m) { $selected += $i }
}
if ($selected.Count -eq 0) {
    $cats = @($allItems | ForEach-Object { [string](Get-PropSafe $_ 'Category') } | Sort-Object -Unique) -join ', '
    throw ('拒绝执行：-Select 没有命中任何条目。清单中可用的 Category: ' + $cats)
}
foreach ($s in $selList) {
    $found = $false
    foreach ($i in $allItems) {
        if ([string](Get-PropSafe $i 'Category') -eq $s -or [string](Get-PropSafe $i 'Name') -eq $s) { $found = $true; break }
    }
    if (-not $found) { $script:Notes += ('选择词 "' + $s + '" 未在清单中命中任何条目（请检查拼写）。') }
}

# ---------- 顺序不变量：清空回收站排最前（对齐上游 Cleaner.cs:27-28） ----------
$ordered = @()
foreach ($i in $selected) { if ((Get-PropSafe $i 'Action') -eq 'EmptyRecycleBin') { $ordered += $i } }
foreach ($i in $selected) { if ((Get-PropSafe $i 'Action') -ne 'EmptyRecycleBin') { $ordered += $i } }
$selected = $ordered

# ---------- 条目指纹（Path+Bytes+Action+Tier）+ stage 文件哈希 ----------
$fpLines = @()
foreach ($i in $selected) {
    $fpLines += (([string](Get-PropSafe $i 'Path')) + '|' + ([string](Get-PropSafe $i 'Bytes')) + '|' +
                 ([string](Get-PropSafe $i 'Action')) + '|' + ([string](Get-PropSafe $i 'Tier')))
}
$fpLines = @($fpLines | Sort-Object)
$tmpFp = Join-Path $env:TEMP ('disk-space-review-fp-' + [Guid]::NewGuid().ToString('N') + '.txt')
Set-Content -LiteralPath $tmpFp -Value ($fpLines -join "`n") -Encoding UTF8
$itemsFp = (Get-FileHash -LiteralPath $tmpFp -Algorithm SHA256).Hash
Remove-Item -LiteralPath $tmpFp -Force -ErrorAction SilentlyContinue   # 仅删本脚本自造的临时指纹文件，绝不用于用户路径
$fileHash = (Get-FileHash -LiteralPath $Stage -Algorithm SHA256).Hash
$confirmedPath = $Stage + '.confirmed.json'

# ---------- 逐条静态复核 ----------
$deletable = @()
$script:VolAcc = @{}       # 本批预估增量（字节）/盘符，用于配额闸门累计
foreach ($i in $selected) {
    $nm   = [string](Get-PropSafe $i 'Name')
    $cat  = [string](Get-PropSafe $i 'Category')
    $path = [string](Get-PropSafe $i 'Path')
    $tier = [string](Get-PropSafe $i 'Tier')
    $act  = [string](Get-PropSafe $i 'Action')
    $by   = [long](Get-PropSafe $i 'Bytes')
    $why  = [string](Get-PropSafe $i 'Reason')

    Write-Output ''
    Write-Output (('条目 [{0}] {1} ｜ {2} ｜ Tier={3} ｜ Action={4}') -f $cat, $nm, (Format-Bytes $by), $tier, $act)
    if ($path) { Write-Output ('      路径: ' + $path) }
    if ($why)  { Write-Output ('      理由: ' + $why) }

    if ($tier -eq 'Keep') {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i 'Keep 档位永不删除（SKILL 分档契约），只保留其交还建议。'
        Write-Output '      复核: Skipped —— Keep 档永不进入删除。'
        continue
    }
    if ($act -eq 'EmptyRecycleBin') {
        $deletable += , @{ Kind = 'Empty'; Item = $i; Path = $path }
        Write-Output '      复核: 将走 SHEmptyRecycleBinW（需 -ConfirmEmptyRecycleBin）。'
        continue
    }
    if ($act -ne 'Delete' -and $act -ne 'Recycle') {
        # Handoff / Blocked / None / SteamUninstall / OpenSettings / TurnOffHibernation 一律拒绝执行删除
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i ('Action=' + $act + '：不属于可执行删除，一律拒绝执行；按理由中的官方路径交还处理。')
        Write-Output ('      复核: Skipped —— Action=' + $act + '，不代为执行。')
        continue
    }
    if (-not $path) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i '条目没有路径（Blocked 占位）。'
        continue
    }
    if (-not (Test-Path -LiteralPath $path)) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i ('路径已不存在（清单过期）: ' + $path)
        Write-Output '      复核: Skipped —— 路径已不存在。'
        continue
    }
    try {
        $null = Test-PathGuard -Path $path
    } catch {
        # 护栏"拒绝操作：…"结构化上报为 Denied——绝不伪装成"没删成"
        $script:Cnt.DeniedItems += 1
        Add-Row 'Denied' $i $_.Exception.Message
        Write-Output ('      复核: Denied —— ' + $_.Exception.Message)
        continue
    }

    # ---- 卷状态 + 配额闸门（防弹窗挂死的唯一手段） ----
    if ($path -match '^([A-Za-z]):') { $L = $Matches[1].ToUpper() } else { $L = '' }
    if (-not $L) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i '无法确定盘符，回收拒绝执行。'
        continue
    }
    $vs = Get-VolumeState $L
    if (-not $script:VolAcc.ContainsKey($L)) { $script:VolAcc[$L] = [long]0 }
    $acc = $script:VolAcc[$L]
    if ($vs.Nuke) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i ('卷 ' + $L + ': ' + $vs.QuotaBasis + '——"回收"会直接永久删除，违背回收站契约，拒绝执行。请手工处理。')
        continue
    }
    if ($vs.QuotaMB -lt 0) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $i ('卷 ' + $L + ': 配额与用量均不可确定——无法预判弹窗风险，拒绝回收，请手工处理。')
        continue
    }
    $quotaB = [long]$vs.QuotaMB * 1MB
    $usedB = 0
    if ($vs.UsedMB -ge 0) { $usedB = [long]$vs.UsedMB * 1MB }
    if ($by -gt $quotaB -or ($vs.UsedMB -ge 0 -and ($usedB + $acc + $by) -gt $quotaB)) {
        $script:Cnt.SkippedItems += 1
        $ub = '未测得'
        if ($vs.UsedMB -ge 0) { $ub = Format-Bytes $usedB }
        Add-Row 'Skipped' $i ('配额预判超限（卷 ' + $L + ' 配额 ' + (Format-Bytes $quotaB) + '，' + $vs.QuotaBasis + '；回收站当前用量 ' + $ub + '，本批已累计 ' + (Format-Bytes $acc) + '）。回收会触发系统确认弹窗，本工具不冒险，请手工在资源管理器处理或先调整该卷回收站配额。')
        Write-Output '      复核: Skipped —— 回收站配额预判超限。'
        continue
    }
    $script:VolAcc[$L] = $acc + $by
    $deletable += , @{ Kind = 'Target'; Item = $i; Path = $path; Letter = $L }
}

# ---------- 两段式硬边界 ----------
if (-not $Apply) {
    Write-Output ''
    Write-Output '=== 演练模式（未带 -Apply）：以上只是计划，一个文件都不会动 ==='
    foreach ($vk in @($script:Vol.Keys | Sort-Object)) {
        $vs = $script:Vol[$vk]
        $ub = '未测得'
        if ($vs.UsedMB -ge 0) { $ub = Format-Bytes ([long]$vs.UsedMB * 1MB) + '（' + $vs.UsedBasis + '）' }
        Write-Output ('卷 ' + $vk + ': 回收站用量 ' + $ub + ' ｜ 配额 ' + $(if ($vs.QuotaMB -ge 0) { Format-Bytes ([long]$vs.QuotaMB * 1MB) + '（' + $vs.QuotaBasis + '）' } else { '未知' }))
    }
    $confObj = [pscustomobject]@{
        stage        = (Get-NormPath $Stage)
        stage_sha256 = $fileHash
        items_fp     = $itemsFp
        selected     = $fpLines
        created      = (Get-Date).ToString('o')
    }
    $confObj | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $confirmedPath -Encoding UTF8
    Write-Output ('复核指纹已写入: ' + $confirmedPath)
    $selArg = ($Select -join ',')
    Write-Output ('待执行条目: ' + $deletable.Count + '。确认无误后执行：')
    Write-Output ('  powershell -NoProfile -ExecutionPolicy Bypass -File ' + $PSCommandPath + `
        ' -Stage "' + $Stage + '" -Select ' + $selArg + ' -Apply' + `
        $(if ($ConfirmEmptyRecycleBin) { ' -ConfirmEmptyRecycleBin' } else { '' }))
    Write-Output '（清单文件若在此之后被改动，-Apply 会拒绝执行，需重新演练。）'
    Write-Summary $false
    exit 0
}
if (-not (Test-Path -LiteralPath $confirmedPath)) {
    throw ('拒绝执行：-Apply 前必须先做一轮不带 -Apply 的演练复核（两段式硬边界）。缺少 ' + $confirmedPath)
}
$confRead = $null
try { $confRead = Get-Content -Raw -Encoding UTF8 -LiteralPath $confirmedPath | ConvertFrom-Json } catch { }
if ($null -eq $confRead) { throw '拒绝执行：confirmed 文件不可读或损坏。删除它并重新演练。' }
if ([string](Get-PropSafe $confRead 'stage_sha256') -ne $fileHash) {
    throw '拒绝执行：stage.json 在演练之后被修改过（文件哈希不一致）。请重新演练复核。'
}
if ([string](Get-PropSafe $confRead 'items_fp') -ne $itemsFp) {
    throw '拒绝执行：选定条目（Path+Bytes+Action+Tier 指纹）与演练复核时不一致——清单被篡改或本次选择不同。请重新演练。'
}

# ---------- 卷空闲基线（口径一） ----------
$dl = @()
foreach ($d in $deletable) {
    if ($d.Path -match '^([A-Za-z]):') { $dl += $Matches[1].ToUpper() }
}
$script:DrvLetters = @($dl | Sort-Object -Unique)
$script:FreeBefore = @{}
foreach ($x in $script:DrvLetters) { $script:FreeBefore[$x] = Get-DriveFree ($x + ':\') }

# ---------- 回收原语 ----------
function Invoke-RecyclePath {
    param([string]$Path)                     # 返回十六进制字符串，如 '00000000'
    if ($RecycleBinProbe) {
        # 测试钩子：**只伪造判定结果与返回码，绝不触碰文件系统**（lead 决策 A）。
        #   'SUCCESS'      → 返回 S_OK，主循环把目标视为已回收（$script:Simulated 水印强制）；
        #   '0x80070005' 等 → 返回注入码，目标本就不会消失，验证"硬拒绝→Failed→不降级"；
        #   '0x00000000'   → 注入 S_OK 但不设 Simulated，验证"成功码而文件仍在"=Unexpected 中止。
        # 真实执行绝不携带此参数；生产路径不存在任何删除用户文件的代码分支。
        if ([string]$RecycleBinProbe -eq 'SUCCESS') { return '00000000' }
        return ([string]$RecycleBinProbe).Replace('0x', '').ToUpper()
    }
    $op = New-Object ROOMYSHFILEOPSTRUCTW
    $op.hwnd = [IntPtr]::Zero
    $op.wFunc = 3                             # FO_DELETE
    # 标志位（MSDN 标准值）：FOF_SILENT 0x4 | FOF_NOCONFIRMATION 0x10 | FOF_ALLOWUNDO 0x40 |
    #   FOF_NOCONFIRMMKDIR 0x200 | FOF_NOERRORUI 0x400 | FOF_WANTNUKEWARNING 0x4000 = 0x4654。
    # FOF_WANTNUKEWARNING 必须保留：去掉它，超配额时不是"不弹窗"，而是**静默永久删除**——
    #   比挂死更糟。正确组合 = 保留该标志（宁可失败也不静默销毁）+ 调用前配额闸门拦下超限项。
    #   注意勿写成 0x10000——那不属于 SHFILEOPSTRUCT 标志（属 IFileOperation 的 FOFC 系列），
    #   传了会被静默忽略，等于没开 nuke 警告防护。
    $op.fFlags = 0x4 + 0x10 + 0x40 + 0x200 + 0x400 + 0x4000
    $op.pFrom = $Path + "`0"                  # + 封送自动补的终止符 = 双 null（缺了会越界读）
    $op.pTo = "`0"                            # 空目标同样必须双 null；给 '' 只封送出单个 \0
    $op.lpName = ''
    $ret = [RoomyCleanNative]::SHFileOperationW([ref]$op)
    $hx = '{0:X8}' -f $ret
    if ($op.fAnyOperationsAborted -ne 0) { return $hx + 'A' }   # 后缀 A=Aborted
    return $hx
}
function Find-RecycleMarker {
    # 在 <卷>:\$Recycle.Bin\<SID> 的**新增** $I 元数据里找原始文件名（UTF16 内容匹配）。
    # 返回 'HIT' / 'MISS' / 'NOACCESS'。方法自校验：对既有 $I 条目 5/5 可命中（2026-12-13 实测）。
    param([string]$Path, [long]$SinceTicks)
    $L = ''
    if ($Path -match '^([A-Za-z]):') { $L = $Matches[1].ToUpper() }
    if (-not $L) { return 'NOACCESS' }
    $sid = ''
    try { $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value } catch { return 'NOACCESS' }
    $binDir = $L + ':\$Recycle.Bin\' + $sid
    if (-not (Test-Path -LiteralPath $binDir)) { return 'NOACCESS' }
    $leaf = ''
    try { $leaf = [System.IO.Path]::GetFileName($Path.TrimEnd('\')) } catch { $leaf = $Path }
    try {
        foreach ($f in @(Get-ChildItem -LiteralPath $binDir -Force -Filter '$I*' -File -ErrorAction Stop)) {
            if ($f.LastWriteTimeUtc.Ticks -lt $SinceTicks) { continue }
            $b = Get-Content -LiteralPath $f.FullName -Encoding Byte -TotalCount 1600 -ErrorAction SilentlyContinue
            if ($null -eq $b -or $b.Count -eq 0) { continue }
            $s = [System.Text.Encoding]::Unicode.GetString($b)
            if ($s -and $s.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return 'HIT' }
        }
    } catch { return 'NOACCESS' }
    return 'MISS'
}

# ---------- 回收能力探针（按卷，沙箱降级防护，apply 前执行） ----------
# 本机实测（重要）：在 DSH 沙箱（workspace-write）内，SHFileOperationW 带 FOF_ALLOWUNDO 时
# 返回 0x00000000「成功」、源文件确实消失，但 C:\$Recycle.Bin\<SID> 物理上不新增 $I/$R
# —— 回收被**静默降级为永久删除**。同一段 P/Invoke 在沙箱外则正常生成 $I/$R。
# 结论：返回码与"文件消失"两项都不足以证明进了回收站，必须主动探针。
# 探针**按卷独立**：多盘场景（如外接盘上的 Steam 库）不能因系统盘探针失败误拦其它卷。
function Test-RecycleCapability {
    param([string]$Letter, [string]$HostDir)     # 该卷一个可写宿主目录（放探针文件用）
    $res = [pscustomobject]@{ Ok = $false; Detail = '' }
    if (-not $script:Native) { $res.Detail = '原生 API 未加载（语言模式受限或 Add-Type 失败）'; return $res }
    $sid = ''
    try { $sid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value } catch { }
    if (-not $sid) { $res.Detail = '无法取得当前 SID'; return $res }
    $binDir = $Letter + ':\$Recycle.Bin\' + $sid
    if (-not (Test-Path -LiteralPath $binDir)) { $res.Detail = ('回收站目录不存在：' + $binDir); return $res }
    if (-not $HostDir -or -not (Test-Path -LiteralPath $HostDir)) { $res.Detail = '探针宿主目录不可用'; return $res }
    $before = @(Get-ChildItem -LiteralPath $binDir -Force -ErrorAction SilentlyContinue).Count
    $probe = Join-Path $HostDir ('roomy-recycle-probe-' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.txt')
    try {
        Set-Content -LiteralPath $probe -Value 'probe' -Encoding ASCII -ErrorAction Stop
    } catch { $res.Detail = ('探针文件无法创建于 ' + $HostDir); return $res }
    # 能力探针必须打真实 API：测试用的 -RecycleBinProbe 注入钩子会伪造返回码，
    # 若不临时清除，探针会把"注入的失败"误判成"环境降级"，使后续注入用例全部失真。
    $savedProbe = $RecycleBinProbe
    $RecycleBinProbe = ''
    $hx = Invoke-RecyclePath $probe
    $RecycleBinProbe = $savedProbe
    Start-Sleep -Milliseconds 500
    $after = @(Get-ChildItem -LiteralPath $binDir -Force -ErrorAction SilentlyContinue).Count
    if ($after -gt $before) {
        $res.Ok = $true
        $res.Detail = ('探针已进回收站（条目 ' + $before + '→' + $after + '）')
    } else {
        $res.Detail = ('探针 ret=0x' + $hx + '、源文件已消失，但回收站条目 ' + $before + '→' + $after +
                       ' 无新增 ⇒ 本环境会把"回收"**静默降级为永久删除**')
    }
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue   # 仅删本脚本自造的探针文件，绝不用于用户路径
    return $res
}

$script:CapBlocked = @{}
$script:CapDetail = @{}
if ($Apply) {
    $hosts = @{}
    foreach ($d in $deletable) {
        if ($d.Kind -ne 'Target') { continue }
        if (-not $hosts.ContainsKey($d.Letter)) { $hosts[$d.Letter] = $d.Path }
    }
    if ($hosts.Count -gt 0 -and $RecycleBinProbe) {
        # 注入模式（仅测试观察用例）：探针**照常真调 API**——降级场景必须能被 canary 观察到；
        # 但探针结果不拦截条目（注入本身走模拟通道，条目账目按注入码判定）。
        Write-Output ('回收能力探针：注入模式（-RecycleBinProbe=' + $RecycleBinProbe + '）——探针真调 API 仅观察，不拦截；本轮不是真实运行。')
        foreach ($L in @($hosts.Keys | Sort-Object)) {
            $pp0 = $hosts[$L]
            $hostDir = ''
            if (Test-Path -LiteralPath $pp0 -PathType Container) { $hostDir = $pp0 } else { $hostDir = Split-Path $pp0 -Parent }
            $cap = Test-RecycleCapability $L $hostDir
            $script:CapDetail[$L] = $cap.Detail
            Write-Output ('回收能力探针(观察) ' + $L + ': ' + $(if ($cap.Ok) { '通过 — ' } else { '失败 — ' }) + $cap.Detail)
        }
    } else {
        foreach ($L in @($hosts.Keys | Sort-Object)) {
            $pp0 = $hosts[$L]
            $hostDir = ''
            if (Test-Path -LiteralPath $pp0 -PathType Container) { $hostDir = $pp0 } else { $hostDir = Split-Path $pp0 -Parent }
            $cap = Test-RecycleCapability $L $hostDir
            $script:CapDetail[$L] = $cap.Detail
            Write-Output ('回收能力探针 ' + $L + ': ' + $(if ($cap.Ok) { '通过 — ' } else { '失败 — ' }) + $cap.Detail)
            if (-not $cap.Ok) { $script:CapBlocked[$L] = $true }
        }
        if ($hosts.Count -gt 0 -and $script:CapBlocked.Count -eq $hosts.Count) {
            Write-Output '⇒ 本批涉及的每个卷都探测失败，Target 条目全部拒绝执行（Empty 条目不受影响，它走独立的 SHEmptyRecycleBinW）。本 skill 的唯一恢复途径是回收站；'
            Write-Output '  当回收站不可用时把它当成可清理，等于无监督的永久删除，违反 SKILL 契约。'
            Write-Output '  请在无文件沙箱限制的终端里重跑本脚本（或改用资源管理器手工删除）。'
            # 注意：此处不能 exit——exit 会吞掉 Empty 条目与分账。标记为全卷 blocked，
            # 由执行第三步按卷 Skipped，汇总照常输出。
        } elseif ($script:CapBlocked.Count -gt 0) {
            Write-Output ('⇒ 回收能力不可信卷：' + (($script:CapBlocked.Keys | Sort-Object) -join ', ') + '，其 Target 条目记 Skipped；其余卷正常回收。')
        }
    }
}

# ---------- 执行第一步：清空回收站必须最先（顺序不变量：否则刚回收的又被清掉） ----------
foreach ($d in $deletable) {
    if ($d.Kind -ne 'Empty') { continue }
    $it = $d.Item
    $rt = [string]$d.Path
    $root = ''
    if ($rt -match '^([A-Za-z]:)') { $root = $Matches[1] + '\' }
    if (-not $ConfirmEmptyRecycleBin) {
        $script:Cnt.DeniedItems += 1
        Add-Row 'Denied' $it '清空回收站必须同时带 -ConfirmEmptyRecycleBin：agent 层须先向用户确认——清空后回收站内一切内容不可再恢复。'
        Write-Output '      执行: Denied —— 缺少 -ConfirmEmptyRecycleBin。'
        continue
    }
    if (-not $root) {
        $script:Cnt.FailedItems += 1
        Add-Row 'Failed' $it ('无法从条目路径提取盘符: ' + $rt)
        continue
    }
    $ret = [RoomyCleanNative]::SHEmptyRecycleBinW([IntPtr]::Zero, $root, 7)   # NOCONFIRMATION|NOPROGRESSUI|NOSOUND
    $hx = '{0:X8}' -f $ret
    if ($hx -eq '00000000') {
        $script:Cnt.EmptyBinDone += 1
        Add-Row 'Recycled' $it ('已清空 ' + $root + ' 回收站 (0x' + $hx + ')。是否真的释放了空间，以卷空闲实测差值为准，不以本条为准。')
    } elseif ($hx -eq '8000FFFF') {
        # 歧义返回码：卷有回收站→"已为空"；卷根本没有回收站→不是成功
        if (Test-Path -LiteralPath ($root + '$Recycle.Bin')) {
            $script:Cnt.EmptyBinDone += 1
            Add-Row 'Recycled' $it (string)(('卷 ' + $root + ' 回收站本来就为空 (0x' + $hx + ')。'))
        } else {
            $script:Cnt.FailedItems += 1
            Add-Row 'Failed' $it ('卷 ' + $root + ' 无回收站，SHEmptyRecycleBinW 返回 0x' + $hx + '——按失败处理而非"已清空"。')
        }
    } elseif ($hx -eq '80004004') {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $it '清空被取消（E_ABORT）。'
    } else {
        $script:Cnt.FailedItems += 1
        Add-Row 'Failed' $it ('SHEmptyRecycleBinW 返回 0x' + $hx + '（盘符 ' + $root + '）。')
    }
}

# ---------- 执行第三步：逐条目回收（消失复查 + $I 元数据双关；探测失败卷整卷拒绝） ----------
$youngCut = (Get-Date).AddDays(-1)
$batchSince = [DateTime]::UtcNow.AddSeconds(-2).Ticks
$pending = @()          # 第一阶段结果：内联 +=，不用泛型集合
foreach ($d in $deletable) {
    if ($d.Kind -ne 'Target') { continue }
    $it = $d.Item
    $path = $d.Path
    $cat = [string](Get-PropSafe $it 'Category')
    $by = [long](Get-PropSafe $it 'Bytes')

    if ($script:CapBlocked.ContainsKey($d.Letter)) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $it ('卷 ' + $d.Letter + ' 回收能力探针失败（' + $script:CapDetail[$d.Letter] + '），未执行任何删除动作。')
        continue
    }
    if ($script:BatchFatal) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $it '本批已因意外返回码中止，未执行。'
        continue
    }
    if ($script:VolHalted.ContainsKey($d.Letter)) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $it ('卷 ' + $d.Letter + ' 已因"返回值与副作用不一致"中止，本条目未执行。')
        continue
    }

    # 构造目标列表：文件=自身；目录=第一层子项（容器根保留，对齐"root 永不删"）
    $targets = @()
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $targets += $path
    } else {
        foreach ($c in @(Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue)) {
            if (($c.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if ($c.Name -eq '.net') { continue }
            if ($cat -eq 'temp' -and (-not ($c -is [System.IO.DirectoryInfo])) -and $c.LastWriteTime -gt $youngCut) {
                $script:Cnt.YoungFiles += 1          # temp 类只清一天前的（scan 阶段承诺的年龄闸）
                continue
            }
            $targets += $c.FullName
        }
    }

    if ($targets.Count -eq 0) {
        $script:Cnt.SkippedItems += 1
        Add-Row 'Skipped' $it '目录下无应回收的子项（空目录或全被年龄闸/链接规则保留）。'
        continue
    }

    $done = 0; $errs = @(); $gone = @(); $hards = @()
    foreach ($t in $targets) {
        $hx = Invoke-RecyclePath $t
        # "是否已回收"判定单点（lead 决策 A）：注入 SUCCESS 时视为已回收（Simulated 水印强制），
        # 其余情况一律以 Test-Path 复查为准。
        $vanished = [bool]$script:Simulated
        if (-not $vanished) { $vanished = -not (Test-Path -LiteralPath $t) }
        $code = $hx
        if ($code.EndsWith('A')) { $code = $code.Substring(0, $code.Length - 1) }
        if ($vanished) {
            $done += 1
            $gone += $t
        } elseif ($code -eq '00000000') {
            # S_OK 而目标仍在：返回值与副作用不一致。这正是沙箱降级（静默永久删除）的危险信号
            # ——与"文件消失但无 $I"同源。**最高危**：中止该卷剩余条目，绝不重试。
            $script:Unexpected = $true
            $script:VolHalted[$d.Letter] = $true
            Write-Output ('严重告警：SHFileOperationW 返回 S_OK 但目标未消失（' + $t + '）——这是未测过的降级路径，' +
                          '不能判定其进了回收站；已中止本卷剩余条目以防误删。退出码将为 4。')
            $errs += ('异常 ' + $t + ' ret=0x' + $hx + '（成功码但文件仍在）')
            break
        } elseif ($code -eq '80070005' -or $code -eq '80004005') {
            # 已知硬拒绝码：文件未动、语义明确（卷回收站被禁用/被沙箱拒绝写入）。
            # **不中止整批**，但单列 HardDenied 账目并说明"该卷回收站被禁用/沙箱不可写"（lead 决策 2）。
            $hards += ($t + ' ret=0x' + $hx)
        } else {
            # 意外返回码：语义未知，中止整批。
            $script:BatchFatal = $true
            $errs += ('意外返回码，本批中止 ' + $t + ' ret=0x' + $hx)
            break
        }
    }
    $script:Cnt.RecycledFiles += $done        # 回收条目计入 RecycledFiles；Files 只算真正腾出空间的文件
    $pending += , @{ Item = $it; By = $by; Done = $done; Total = $targets.Count; Errs = $errs; Gone = $gone; Letter = $d.Letter; Hards = $hards }
}

# 第二阶段：对"调用成功且复查消失"的路径核回收站元数据，然后才分账
# （该卷探针已过 = SID 可枚举且回收链可用，marker 核验有意义；注入模拟模式跳过核验并强制水印）
foreach ($p in $pending) {
    $it = $p.Item; $by = $p.By; $done = $p.Done; $total = $p.Total; $errs = $p.Errs; $gone = $p.Gone; $hards = $p.Hards
    $conf = 0; $unk = 0; $sus = 0
    if ($script:Simulated) {
        # 注入模拟与真实"目录不可读、无法核验"共用同一 unk 记账通道——
        # 6b 的断言因此同时覆盖 NOACCESS 分支的行为（消失但不可证实 ⇒ 成功但明示未核验）。
        $unk = $done
    } else {
        foreach ($g in $gone) {
            $mk = Find-RecycleMarker $g $batchSince
            if ($mk -eq 'HIT') { $conf += 1 }
            elseif ($mk -eq 'NOACCESS') { $unk += 1 }
            else { $sus += 1 }
        }
    }
    if ($done -eq 0 -and $errs.Count -eq 0 -and $hards.Count -gt 0) {
        # 纯系统硬拒绝：不是"没删成"的失败，是"该卷回收站被禁用/沙箱不可写"的环境事实——单列。
        $script:Cnt.HardDeniedItems += 1
        Add-Row 'HardDenied' $it ('卷 ' + $p.Letter + ' 回收站被系统硬拒绝（' + (($hards | Select-Object -First 2) -join ' | ') +
            '）：文件未动。该卷回收站可能被禁用或本会话沙箱不可写——请在资源管理器手工处理，或在普通终端（无文件沙箱）重跑本命令。本批其余条目继续。')
        continue
    }
    if ($done -eq 0) {
        $script:Cnt.FailedItems += 1
        $reasons = (($errs | Select-Object -First 2) -join ' | ')
        $extra = ''
        if ($reasons -match '异常|意外') { $extra = '（返回值与副作用不一致或未知码：该卷/本批已中止，勿重试）' }
        Add-Row 'Failed' $it ('回收失败: ' + $reasons + $extra + '。未做任何永久删除。')
        continue
    }
    if ($errs.Count -eq 0 -and $sus -eq 0 -and $done -eq ($total - $hards.Count)) {
        $script:Cnt.RecycledItems += 1
        $script:Cnt.RecycledBytes += $by
        $note = '回收并复查消失 ' + $done + '/' + $total + ' 项'
        if ($hards.Count -gt 0) { $note += ('，' + $hards.Count + ' 项被系统硬拒绝（文件未动）') }
        if ($script:Simulated) {
            $script:Cnt.SimItems += 1
            $note = '[注入模拟，未验证真实回收] ' + $note + ('，' + $unk + ' 项为注入模拟、无法以回收站元数据核验') + '；本轮数字不代表回收站真实状态。'
        } else {
            if ($conf -gt 0) { $note += ('，回收站元数据已证实 ' + $conf + ' 项') }
            if ($unk -gt 0) { $note += ('，' + $unk + ' 项因回收站目录不可读未能核验') }
            $note += '；条目根目录本体保留。回收条目计入 RecycledFiles 而非 Files（进回收站≠腾出空间）。'
        }
        Add-Row 'Recycled' $it $note
    } elseif ($sus -gt 0) {
        # 文件消失但回收站没有对应元数据——环境疑似静默硬删，必须如实说，不记回收
        $script:Cnt.FailedItems += 1
        Add-Row 'Failed' $it ('已消失 ' + $done + '/' + $total + ' 项，其中 ' + $sus + ' 项在回收站无新增元数据——疑似被环境静默永久删除，实际不可恢复，请核对回收站！本条目不计入 Recycled。')
    } else {
        $script:Cnt.FailedItems += 1
        Add-Row 'Failed' $it ('部分回收 ' + $done + '/' + $total + '（已消失数计入文件账）；剩余原因: ' + (($errs | Select-Object -First 2) -join ' | '))
    }
}

# ---------- 卷空闲终值 + 汇总 ----------
$script:FreeAfter = @{}
foreach ($x in $script:DrvLetters) { $script:FreeAfter[$x] = Get-DriveFree ($x + ':\') }
Write-Summary $true

# ---------- 退出码（lead 决策 C+2）：0=正常 ｜ 2=账上有 Failed ｜ 4=该环境不支持回收站删除 ----------
# 4 覆盖三种"环境性拒绝"：全卷探针失败；出现返回值与副作用不一致/意外码中止；
# 或账上有 HardDenied（卷回收站被禁用/沙箱不可写——这正是"环境不支持"的直接证据，
# 比探针更进一步：它说明回收动作会被静默吞掉或拒绝，本就不该在此环境跑删除）。
$script:ExitCode = 0
if ($Apply -and (($script:Unexpected -or $script:BatchFatal) -or $script:Cnt.HardDeniedItems -gt 0 -or
    ($null -ne $hosts -and $hosts.Count -gt 0 -and $script:CapBlocked.Count -eq $hosts.Count -and -not $RecycleBinProbe))) {
    $script:ExitCode = 4
} elseif ($Apply -and $script:Cnt.FailedItems -gt 0) {
    $script:ExitCode = 2
}
exit $script:ExitCode








