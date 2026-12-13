<#
guard.ps1 — 共享护栏。被 scan/dupes/apps/clean 以 dot-source 方式复用。

设计来源：krezio/roomy 的 FileOps.Guard + SafeFs.TrustedPath（MIT），
并按本机审计结论补强了上游缺失的四条（祖先前缀、OneDrive、Users\Public、UNC）。

失败策略：一律 **抛错**，不静默跳过。
  上游 Cleaner.cs:80 把 Guard 抛出的异常 catch 成"没删成"，
  在无人值守的 agent 场景里，那等于把一次拒绝伪装成一次失败——必须结构化上抛。
#>

Set-StrictMode -Version 2.0

# StrictMode 2.0 下读取未定义的 script 变量会抛错，必须先声明（这也是上面缓存的开关位）。
$script:ProtectedCache = $null

# ---------- 受保护位置：必须分两层 ----------
# 关键教训（上游 safety 审计 1.3 节已警告，勿再犯）：
#   %LOCALAPPDATA% / %APPDATA% / %USERPROFILE% / C:\Users 既是「保护对象」
#   又是「所有缓存条目的父根」。若对它们做前缀拦截，
#   %LOCALAPPDATA%\pip\Cache 之类会被全部误杀，skill 直接失去意义。
#
#   Tier A = ExactOnly  ：目录**本体**不得被整体抹掉，其下子条目可以清理。
#   Tier B = Subtree    ：本体与**整棵子树**都不得删除。
#
# 归属依据：Tier B 装的是用户工作数据与系统组件；Tier A 装的是「容器」。
function Get-ProtectedLayer {
    if ($script:ProtectedCache) { return $script:ProtectedCache }

    $special = {
        param([System.Environment+SpecialFolder]$f)
        try { [Environment]::GetFolderPath($f) } catch { $null }
    }
    $up        = & $special 'UserProfile'
    $local     = & $special 'LocalApplicationData'
    $roaming   = & $special 'ApplicationData'
    $programCd = & $special 'CommonApplicationData'
    $windows   = $env:SystemRoot

    # Tier A —— 只禁「把这个目录整个抹掉」，其下子条目可清理
    # ProgramData 归此层：上游 Scanner.cs:238 的 ProgramData\NVIDIA Corporation\NV_Cache 与
    # :269 的 ProgramData\Microsoft\Windows\WER 都派生自它，若整棵子树封死，这两类条目
    # 永远无法执行——那是给出一个执行不了的承诺。高危子路径改由下面具名禁区处理。
    $exact = @(
        $up, $local, $roaming, $programCd,
        (Split-Path $up -Parent),               # C:\Users
        (Join-Path $up 'Downloads')             # 上游语义 "Downloads (as a folder)"
    ) | Where-Object { -not [string]::IsNullOrEmpty($_) }

    # Tier B —— 本体与子树全禁
    $subtree = @(
        $windows,
        (Join-Path $windows 'System32'),
        $env:ProgramFiles,
        ${env:ProgramFiles(x86)},
        (Join-Path $programCd 'Package Cache'),  # 具名禁区：MSI/MSP，删了影响软件修复与卸载
        'C:\Users\Public',                        # 补充：共享档案
        (Join-Path $up 'OneDrive'),              # 补充：上游完全未处理 OneDrive
        (& $special 'MyDocuments'),
        (& $special 'Desktop'),
        (& $special 'MyPictures'),
        (& $special 'MyVideos'),
        (& $special 'MyMusic')
    ) | Where-Object { -not [string]::IsNullOrEmpty($_) }

    $script:ProtectedCache = [pscustomobject]@{
        ExactOnly = ($exact   | ForEach-Object { Get-NormPath $_ } | Sort-Object -Unique)
        Subtree   = ($subtree | ForEach-Object { Get-NormPath $_ } | Sort-Object -Unique)
    }
    return $script:ProtectedCache
}

function Get-NormPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $p = $Path
    # 注意：对裸盘符（'C:'）与相对路径，GetFullPath 会按**进程 CWD** 展开——
    # 判定就不再是输入的纯函数。调用方必须先过 Test-PathGuard 的绝对路径硬拒；
    # 此处不做二次防御（_test_props B18 钉住该契约）。
    try { $p = [System.IO.Path]::GetFullPath($p) } catch { }
    return $p.TrimEnd('\', '/')
}

# ---------- 安全属性读取器（scan/clean/apps 共用，历史上三处重复定义） ----------
# StrictMode 2.0 下读取不存在属性即抛错；注册表/JSON 的字段都可能缺失。
# 函数名绝不能用 gp/gi/sp 等：它们是内置别名，命令解析 Alias 优先于 Function，
# 自写 `function gp` 会被别名劫持（apps.ps1 实测踩过，_test_props B09 钉住）。
function Get-Prop {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    $pi = $Obj.PSObject.Properties[$Name]
    if ($null -ne $pi) { return $pi.Value }
    return $null
}

# 路径的每一级祖先（含自身）
function Get-PathChain {
    param([string]$Norm)
    $out = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrEmpty($Norm)) { return ,$out }
    $idx = 0
    while ($true) {
        $next = $Norm.IndexOf('\', $idx)
        if ($next -lt 0) { [void]$out.Add($Norm); break }
        [void]$out.Add($Norm.Substring(0, $next))
        $idx = $next + 1
        if ($idx -ge $Norm.Length) { break }
    }
    return ,$out
}

# ---------- 核心守卫 ----------
<#
Test-PathGuard —— 命中即 throw，消息一律以「拒绝操作：」开头，便于上层结构化判别。
 0. 非绝对路径（相对路径、裸盘符 'C:'）—— 判定必须与进程 CWD 无关（2026-12-13 审计反例：
     GetFullPath 按 CWD 展开 'C:'，CWD 落在非禁区时整条护栏被绕过）
  1. 盘符根 / UNC 根 / 长度 ≤ 3
  2. 自身精确命中 Tier A（容器目录本体）
  3. 自身或任一祖先命中 Tier B（子树禁区）
  4. 路径任一层是 reparse point（junction / symlink / mount point）
  5. 涉及 .net 运行时解包目录
#>
function Test-PathGuard {
    param([Parameter(Mandatory)][string]$Path)

    # 判定的纯函数性：拒绝一切依赖进程 CWD 才能解释的输入形态。
    # 顺序刻意如下：UNC 先给专属文案（回归测试钉着），再拒绝其余非盘符绝对形态。
    # 允许：X:\... 与 X:/...。拒绝：'C:'、'\..'（无盘符根）、一切相对路径。
    if ($Path.StartsWith('\\')) {
        throw "拒绝操作：UNC 路径 '$Path'。本 skill 不在网络位置执行删除。"
    }
    if ($Path -notmatch '^[A-Za-z]:[\\/]') {
        throw "拒绝操作：'$Path' 不是带盘符的绝对路径。相对路径/裸盘符的判定取决于进程 CWD，护栏拒绝这种不确定性。"
    }
    $norm = Get-NormPath $Path
    if ($norm.Length -le 3) {
        throw "拒绝操作：疑似盘符根或过短路径 '$Path'。"
    }

    $layer = Get-ProtectedLayer
    $chain = Get-PathChain $norm

    foreach ($p in $layer.ExactOnly) {
        if ([string]::Equals($norm, $p, [StringComparison]::OrdinalIgnoreCase)) {
            throw "拒绝操作：'$Path' 是容器目录本体，不得整体抹除。请改为清理其下的具体条目。"
        }
    }
    foreach ($c in $chain) {
        foreach ($p in $layer.Subtree) {
            if ([string]::Equals($c, $p, [StringComparison]::OrdinalIgnoreCase)) {
                throw "拒绝操作：'$Path' 位于禁区 '$p' 之内（含子树），永不进入删除清单。"
            }
        }
    }

    # 逐层检查 reparse point —— 祖先链任一层是链接即整条拒绝
    $probe = $norm
    while ($probe.Length -gt 3) {
        $item = $null
        try { $item = Get-Item -LiteralPath $probe -Force -ErrorAction Stop } catch { break }
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "拒绝操作：'$Path' 的路径上存在链接点 '$probe'（junction/symlink/mount）。绝不穿过链接。"
        }
        $parent = Split-Path $probe -Parent
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $probe) { break }
        $probe = Get-NormPath $parent
    }

    # .net 可能出现在路径链的**任意一层**：只看末级名会放行 .net\app\x.dll（子 agent 实测复现）。
    # 上游靠枚举期跳过 .net 自保；这里是删除前的最后防线，必须查整条链。
    foreach ($c in $chain) {
        if ((Split-Path $c -Leaf) -eq '.net') {
            throw "拒绝操作：'$Path' 的路径链上存在 .net 运行时解包目录 '$c'。删它等于拆掉正在运行的程序自己。"
        }
    }
    return $true
}

# ---------- 树测量（不跟随链接、跳过 .net、可选年龄闸） ----------
function Measure-Tree {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Nullable[TimeSpan]]$MinAge = $null,
        [int]$MaxDepth = 40,
        # 早停谓词（提速 A1 / 反例⑥ B19）：遇到任何 LastWriteTimeUtc 严格新于此 UTC 时刻的文件
        # 立即停止遍历并置 Aborted=$true——调用方据此短路，无需为"含新文件"的目录付全树成本。
        [Nullable[DateTime]]$AbortNewerThanUtc = $null
    )
    $result = [pscustomobject]@{ Bytes = [long]0; Files = 0; Newest = [DateTime]::MinValue; Root = $null; Aborted = $false }

    if (-not (Test-Path -LiteralPath $Path)) { return $result }

    $rootItem = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $rootItem) { return $result }
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $result }
    $result.Root = Get-NormPath $Path

    $cutoff = if ($null -eq $MinAge) { [DateTime]::MaxValue } else { [DateTime]::UtcNow - $MinAge }
    $abortT = if ($null -eq $AbortNewerThanUtc) { [DateTime]::MaxValue } else { $AbortNewerThanUtc }

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $fi = New-Object System.IO.FileInfo $Path
        $result.Newest = $fi.LastWriteTimeUtc
        if ($fi.LastWriteTimeUtc -gt $abortT) { $result.Aborted = $true; return $result }
        if ($fi.LastWriteTimeUtc -le $cutoff) { $result.Bytes = $fi.Length; $result.Files = 1 }
        return $result
    }

    $stack = New-Object System.Collections.Stack
    $rootDi = New-Object System.IO.DirectoryInfo $result.Root
    $stack.Push(@{ Dir = $rootDi; Depth = 0 })

    while ($stack.Count -gt 0 -and -not $result.Aborted) {
        $entry = $stack.Pop()
        $dir = $entry.Dir
        try { $children = @($dir.EnumerateFileSystemInfos()) } catch { continue }
        foreach ($si in $children) {
            if (($si.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            # .NET 的 FileSystemInfo 没有 PowerShell 的 PSIsContainer 扩展属性，必须用类型判断
            if ($si -is [System.IO.DirectoryInfo]) {
                if ($si.Name -eq '.net') { continue }        # 上游 FileOps.cs:23-24 的保命规则
                if ($entry.Depth + 1 -lt $MaxDepth) {
                    $stack.Push(@{ Dir = [System.IO.DirectoryInfo]$si; Depth = $entry.Depth + 1 })
                }
            } else {
                $fi = [System.IO.FileInfo]$si
                if ($fi.LastWriteTimeUtc -gt $abortT) { $result.Aborted = $true; break }
                if ($fi.LastWriteTimeUtc -gt $result.Newest) { $result.Newest = $fi.LastWriteTimeUtc }
                if ($fi.LastWriteTimeUtc -le $cutoff) {
                    $result.Bytes += $fi.Length
                    $result.Files += 1
                }
            }
        }
    }
    return $result
}

# ---------- 展示辅助 ----------
function Format-Bytes {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Get-AgeText {
    param([DateTime]$When)
    if ($When -eq [DateTime]::MinValue) { return 'unknown' }
    $d = ([DateTime]::Now - $When.ToLocalTime()).Days
    if ($d -le 0) { return 'today' }
    if ($d -lt 31)  { return "$d days" }
    if ($d -lt 365) { return ('{0:N0} months' -f [Math]::Round($d / 30.0, 0)) }
    return ('{0:N1} years' -f ($d / 365.0))
}
