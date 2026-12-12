<#
apps.ps1 — 已安装应用的体积清单（**纯只读**：不卸载、不执行 UninstallString、不写注册表）

用法：
  powershell -NoProfile -ExecutionPolicy Bypass -File apps.ps1
  ... -Top 15 -MinSizeMB 100 -Out apps.json

核心设计：每个应用**并列两栏体积**
  · 自报体积 = 注册表 EstimatedSize（KB，安装器自己声明的）
  · 实测体积 = 对 InstallLocation 用 guard.ps1 的 Measure-Tree 真正遍历得到的字节数
两栏不互相替代：实测不可得时明确写「无法实测」，绝不拿自报值冒充实测结果。

来源标注（务必如实转述）
  「实测体积 vs 安装器自报体积并列」这一工作区设计，源自**另一款同名产品**
  roomy-62r.pages.dev 的 Roomy（Proprietary）对外描述的可观察行为，
  **不是 krezio/roomy 的实现**。krezio/roomy（MIT）代码里只有
  LeftoverFinder.InstalledNames() 读这三处卸载注册表，用途是卸载残留的交叉验证，
  没有应用体积清单。见 SKILL.md「来源与可信度边界」表。

只读契约
  1. 全程只用 Get-ChildItem / Get-ItemProperty / Test-Path / Get-Item 与 Measure-Tree，
     不含任何 Remove-Item、New-Item、Set-ItemProperty、Start-Process、UninstallString 调用。
  2. UninstallString 只报告**存在性**，其值既不读取也不执行。
  3. 遍历一律复用 guard.ps1 的 Measure-Tree：它跳过 reparse point、跳过名为 .net 的目录，
     且根目录本身是链接时直接返回未测量（Root = $null）。本脚本不另写遍历。
  4. 需要卸载时只给**逐字的官方路径**，由用户自己执行 —— 对齐上游"卸载器只被确认启动，
     绝不静默执行"的纪律。

可测性：本脚本可被 dot-source（`. apps.ps1`）以导出内部函数供单元验证；
        此时只定义函数、不执行扫描（见 $script:SelfTest）。
#>
[CmdletBinding()]
param(
    [int]    $Top = 30,
    [int]    $MinSizeMB = 50,
    [string] $Out = ''
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guard.ps1')

# 被 dot-source 时 PowerShell 把 InvocationName 记为 '.'，此时只导出函数供自测。
$script:SelfTest = ($MyInvocation.InvocationName -eq '.')

# 判读显著性阈值必须在自测路径下也已定义，故放在 dot-source 守卫之前。
$script:MinBytes = [long]$MinSizeMB * 1MB

# ---------- 安全读取器 ----------
# StrictMode 2.0 下读取不存在的属性即抛错，而卸载键的 DisplayName / Publisher /
# InstallLocation / EstimatedSize 都可能缺失（本机实测 279 个键中 InstallLocation 非空仅 74 个），
# 所以任何注册表属性都必须走这里，不得用 $p.Foo 直接取。
# ⚠️ 函数名绝不能用 gp / gi / sp 之类：PowerShell 里 `gp` 是 Get-ItemProperty 的**内置别名**，
#    而命令解析顺序是 Alias 优先于 Function —— 自写的 `function GP` 会被别名劫持，
#    把上一个 PSObject 当成注册表路径，报出「找不到驱动器 @{...}」这种看似无关的错误。
function Get-Prop {
    param($Obj, [string]$Name)
    if ($null -eq $Obj) { return $null }
    $pi = $Obj.PSObject.Properties[$Name]
    if ($null -ne $pi) { return $pi.Value }
    return $null
}

# 安装器常把整条命令行塞进 InstallLocation，本机实测有 ["C:\Program Files\Argus"] 与
# ["C:\Program Files\Tencent\Weixin"] 两条：不剥掉包裹引号就永远判"路径不存在"，
# 白丢两个本可实测的应用。抽成独立函数，读取与测量两侧各调一次（幂等）。
function Remove-WrapperQuote {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $s = ([string]$Text).Trim()
    if ($s.Length -ge 2) {
        $f = $s.Substring(0, 1)
        $l = $s.Substring($s.Length - 1, 1)
        if (($f -eq '"' -and $l -eq '"') -or ($f -eq "'" -and $l -eq "'")) {
            $s = $s.Substring(1, $s.Length - 2).Trim()
        }
    }
    return $s
}

function Get-TextProp {
    param($Obj, [string]$Name)
    $v = Get-Prop $Obj $Name
    if ($null -eq $v) { return '' }
    return Remove-WrapperQuote $v
}

# EstimatedSize 是 REG_DWORD，单位 **KB**；0 / 缺失 / 非数字 一律视为"未声明"。
function Get-SelfReportBytes {
    param($Obj)
    $v = Get-Prop $Obj 'EstimatedSize'
    if ($null -eq $v) { return [pscustomobject]@{ Known = $false; KB = [long]0; Bytes = [long]0 } }
    if ($v -isnot [int] -and $v -isnot [long]) { return [pscustomobject]@{ Known = $false; KB = [long]0; Bytes = [long]0 } }
    $kb = [long]$v
    if ($kb -le 0) { return [pscustomobject]@{ Known = $false; KB = $kb; Bytes = [long]0 } }
    return [pscustomobject]@{ Known = $true; KB = $kb; Bytes = $kb * 1024L }
}

function Convert-FromInstallDate {
    param($Raw)
    if ($null -eq $Raw) { return $null }
    $s = ([string]$Raw).Trim()
    if ($s -match '^\d{8}$') {
        try { return [DateTime]::ParseExact($s, 'yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
    }
    if ($s.Length -ge 10 -and $s.Substring(0, 10) -match '^\d{4}-\d{2}-\d{2}$') {
        try { return [DateTime]::ParseExact($s.Substring(0, 10), 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
    }
    return $null
}

# ---------- InstallLocation 的"容器根"判定 ----------
# 本机实测：有卸载条目把 InstallLocation 写成 C:\Windows\System32\ ——
# 照测就把整个 System32 算成一个应用的体积，既慢又虚高。
# 这里只借用 guard.ps1 的保护层做**自身精确相等**判断（绝不做祖先检查、绝不调用
# Test-PathGuard：Program Files 下的任何应用子目录都会因祖先命中 Subtree 而被拒）。
function Test-ContainerRoot {
    param([string]$Location)
    $norm = Get-NormPath $Location
    if ($norm.Length -le 3) { return $true }          # 盘符根 / 过短
    $layer = Get-ProtectedLayer
    foreach ($p in $layer.ExactOnly) {
        if ([string]::IsNullOrEmpty($p)) { continue }
        if ([string]::Equals($norm, $p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    foreach ($p in $layer.Subtree) {
        if ([string]::IsNullOrEmpty($p)) { continue }
        if ([string]::Equals($norm, $p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

# ---------- 实测：复用 Measure-Tree，并把它返回的"未测量"翻译成明确原因 ----------
# Measure-Tree 在 路径不存在 与 根本身是 reparse point 两种情况下都返回 Root = $null，
# 单看返回值无法区分；因此本函数先用 Test-Path / Get-Item 定因，再交给 Measure-Tree 遍历。
function Resolve-InstallTarget {
    param([string]$Location)
    $r = [pscustomobject]@{
        Status = ''; Note = ''; Bytes = [long]0; Files = 0; Newest = [DateTime]::MinValue; Path = ''
    }
    if ([string]::IsNullOrWhiteSpace($Location)) {
        $r.Status = 'no-location'
        $r.Note   = '安装器未声明 InstallLocation，无法定位目录，因此无法实测。'
        return $r
    }
    $loc = Remove-WrapperQuote $Location                  # 双保险：调用方忘了剥引号时仍能测到
    $r.Path = Get-NormPath $loc
    if (Test-ContainerRoot $loc) {
        $r.Status = 'container-root'
        $r.Note   = 'InstallLocation 指向的是容器目录（盘符根 / Windows / Program Files / 用户配置根等）而非应用自身目录，实测它等于把整棵树算作这一个应用，故不测量。'
        return $r
    }
    $exists = $false
    try { $exists = [bool](Test-Path -LiteralPath $loc -ErrorAction Stop) } catch {
        $r.Status = 'unreachable'
        $r.Note   = 'InstallLocation 无法判定存在性（路径含非法字符或访问被拒）。'
        return $r
    }
    if (-not $exists) {
        $r.Status = 'missing'
        $r.Note   = 'InstallLocation 声明的目录在当前机器上不存在（可能已部分卸载、装在别处，或注册表值编码有误）。'
        return $r
    }
    $item = $null
    try { $item = Get-Item -LiteralPath $loc -Force -ErrorAction Stop } catch { }
    if ($null -ne $item -and (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)) {
        $r.Status = 'reparse'
        $r.Note   = 'InstallLocation 本身是链接点（junction / symlink / mount）。绝不穿过链接测量，否则会把链接目标算进这个应用。'
        return $r
    }
    $m = Measure-Tree -Path $loc
    if ($null -eq $m.Root) {
        $r.Status = 'unreadable'
        $r.Note   = '目录存在但 Measure-Tree 未能进入（权限或路径状态异常），不产生实测值。'
        return $r
    }
    $r.Status  = 'measured'
    $r.Bytes   = $m.Bytes
    $r.Files   = $m.Files
    $r.Newest  = $m.Newest
    if ($m.Bytes -eq 0 -and $m.Files -eq 0) {
        $r.Note = '目录存在但其中没有可计文件：可能是空目录，也可能是当前权限读不到内容。此值为实测 0，不是"未测"。'
    }
    return $r
}

# ---------- 双口径判读 ----------
function Get-Verdict {
    param([bool]$Measured, [long]$Real, [bool]$SelfKnown, [long]$Self, [string]$Status, [int]$ShareCount)
    # 显著性必须**同时**看倍数与绝对差额。只看倍数（本机首版用 2.0/0.5）会把
    # 「Revit 实测 2.19 GB vs 自报 4.00 GB」判成"两口径吻合"——差了 1.86 GB 却说吻合，
    # 在磁盘清理场景里属于直接误导。阈值：1.5 倍 且 差额 ≥ max(MinSizeMB, 100 MB)。
    $sigBytes = [Math]::Max([long]$script:MinBytes, 100MB)
    $code = ''; $text = ''

    if ($Measured -and $SelfKnown -and $Self -gt 0) {
        $ratio = 0.0
        if ($Self -gt 0) { $ratio = [double]$Real / [double]$Self }
        $delta = $Real - $Self
        if ($ratio -ge 1.5 -and [Math]::Abs($delta) -ge $sigBytes) {
            $code = 'GROWN'
            $text = ('实测是自报的 {0:N1} 倍。安装器只登记它当时投放的文件，所以差额通常来自：装在别处的共享组件、后续更新累积的版本目录、或运行期写进安装目录的数据与缓存。以实测为准。' -f $ratio)
        } elseif ($ratio -le 0.67 -and [Math]::Abs($delta) -ge $sigBytes) {
            $code = 'SHRUNK'
            $text = ('实测只有自报的 {0:N0}%。InstallLocation 可能只覆盖主程序，真实文件在其兄弟目录或 %LOCALAPPDATA%；也可能是卸载已执行但注册表残留、或自报值本身虚高。' -f ($ratio * 100))
        } else {
            $code = 'MATCH'
            $text = ('两口径接近：实测为自报的 {0:N2} 倍，相差 {1}，未达 1.5 倍且 100 MB 的分歧线。' -f $ratio, (Format-Bytes ([Math]::Abs($delta))))
        }
    } elseif ($Measured) {
        $code = 'MEASURED-ONLY'
        $text = '安装器未声明体积（EstimatedSize 缺失或为 0），实测值是唯一依据。'
    } elseif ($SelfKnown) {
        $code = 'SELF-ONLY'
        if ($Status -eq 'no-location') {
            $text = '无法实测，只有自报值：安装器没有声明 InstallLocation，本脚本不猜位置。'
        } else {
            $text = ('无法实测，只有自报值：' + $Status + '。此数不等于实测，请勿当作已验证占用。')
        }
    } else {
        $code = 'UNKNOWN'
        $text = '体积未知：既无自报值也无法实测。不列入任何回收估算。'
    }

    if ($ShareCount -gt 1 -and ($Measured -or $SelfKnown)) {
        $text = ('该目录同时被 ' + $ShareCount + ' 个卸载条目声明，实测体积含共享部分，无法按应用拆分。' + $text)
    }
    return [pscustomobject]@{ Code = $code; Text = $text }
}

# ---------- 控制台渲染（中文按显示宽度补齐，避免 Format-Table 错位） ----------
function Get-ChWidth {
    param([string]$Ch)
    if ($null -eq $Ch -or $Ch.Length -eq 0) { return 0 }
    $c = [int][char]$Ch.Substring(0, 1)
    if ($c -ge 0x1100 -and $c -le 0x115F) { return 2 }
    if ($c -ge 0x2E80 -and $c -le 0x303E) { return 2 }
    if ($c -ge 0x3041 -and $c -le 0x33FF) { return 2 }
    if ($c -ge 0x3400 -and $c -le 0x4DBF) { return 2 }
    if ($c -ge 0x4E00 -and $c -le 0x9FFF) { return 2 }
    if ($c -ge 0xA000 -and $c -le 0xA4CF) { return 2 }
    if ($c -ge 0xAC00 -and $c -le 0xD7A3) { return 2 }
    if ($c -ge 0xF900 -and $c -le 0xFAFF) { return 2 }
    if ($c -ge 0xFE30 -and $c -le 0xFE6F) { return 2 }
    if ($c -ge 0xFF00 -and $c -le 0xFF60) { return 2 }
    if ($c -ge 0xFFE0 -and $c -le 0xFFE6) { return 2 }
    return 1
}
function Get-DisplayWidth {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return 0 }
    $w = 0
    foreach ($ch in $Text.ToCharArray()) { $w += Get-ChWidth ([string]$ch) }
    return $w
}
function Format-Cell {
    param([string]$Text, [int]$Width, [switch]$Right)
    $t = [string]$Text
    if ((Get-DisplayWidth $t) -gt $Width) {
        $sb = New-Object System.Text.StringBuilder
        $cur = 0
        foreach ($ch in $t.ToCharArray()) {
            $cw = Get-ChWidth ([string]$ch)
            if ($cur + $cw -gt $Width - 2) { break }
            [void]$sb.Append($ch); $cur += $cw
        }
        $t = $sb.ToString()
        $pad = $Width - (Get-DisplayWidth $t) - 2
        if ($pad -lt 0) { $pad = 0 }
        return ($t + (' ' * $pad) + '..')
    }
    $pad = $Width - (Get-DisplayWidth $t)
    if ($Right) { return ((' ' * $pad) + $t) }
    return ($t + (' ' * $pad))
}
function Format-MB {
    param([long]$Bytes)
    return ('{0:N0} MB' -f ($Bytes / 1MB))
}
function Get-SizeText {
    param([bool]$Has, [long]$Bytes, [bool]$IsZero)
    if (-not $Has) { return '    —' }
    if ($IsZero)   { return '  0 B' }
    return Format-Bytes $Bytes
}

# ---------- 采集 ----------
function Get-AppRow {
    param([switch]$Collect)
    $sources = @(
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall';                              Label = 'HKLM-64' },
        @{ Path = 'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall';                   Label = 'HKLM-32' },
        @{ Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall';                               Label = 'HKCU' }
    )
    $hiveStat = New-Object System.Collections.Generic.List[object]
    $rows     = New-Object System.Collections.Generic.List[object]
    $seen     = @{}

    foreach ($s in $sources) {
        $st = [pscustomobject]@{ Label = $s.Label; Path = $s.Path; Keys = 0; Unreadable = 0; Present = $false }
        if (-not (Test-Path -LiteralPath $s.Path)) {
            $hiveStat.Add($st) | Out-Null
            continue
        }
        $st.Present = $true
        $subs = @(Get-ChildItem -LiteralPath $s.Path -ErrorAction SilentlyContinue)
        foreach ($k in $subs) {
            $st.Keys = $st.Keys + 1
            $p = $null
            try { $p = Get-ItemProperty -LiteralPath ([string]$k.PSPath) -ErrorAction Stop } catch { $p = $null }
            if ($null -eq $p) { $st.Unreadable = $st.Unreadable + 1; continue }

            $dn   = Get-TextProp $p 'DisplayName'
            $keyName = ''
            try { $keyName = [string]$k.PSChildName } catch { }
            $nameSource = 'DisplayName'
            if ([string]::IsNullOrWhiteSpace($dn)) { $dn = $keyName; $nameSource = 'Key' }
            if ([string]::IsNullOrWhiteSpace($dn)) { continue }          # 连键名都没有：无主体，跳过

            $inst = Get-TextProp $p 'InstallLocation'                     # 已剥掉包裹引号
            $self = Get-SelfReportBytes $p
            $ver  = Get-TextProp $p 'DisplayVersion'
            $pub  = Get-TextProp $p 'Publisher'
            $rawDate = Get-Prop $p 'InstallDate'

            $u1 = Get-Prop $p 'UninstallString'
            $u2 = Get-Prop $p 'QuietUninstallString'
            $hasUninstall = -not ([string]::IsNullOrWhiteSpace([string]$u1))
            $hasQuiet     = -not ([string]::IsNullOrWhiteSpace([string]$u2))
            $wingetId = Get-TextProp $p 'WinGetPackageIdentifier'

            $dupKey = ($dn.ToLowerInvariant() + '|' + (Get-NormPath $inst).ToLowerInvariant() + '|' + $ver.ToLowerInvariant())
            if ($seen.ContainsKey($dupKey)) {
                $prev = $seen[$dupKey]
                if ($prev.Hives -notcontains $s.Label) { $prev.Hives += $s.Label }
                continue
            }

            $rows.Add([pscustomobject]@{
                Name = $dn; NameSource = $nameSource; Publisher = $pub; Version = $ver
                LocationRaw = [string](Get-Prop $p 'InstallLocation'); Location = $inst
                SelfKnown = $self.Known; SelfKB = $self.KB; SelfBytes = $self.Bytes
                InstallDate = (Convert-FromInstallDate $rawDate)
                HasUninstall = $hasUninstall; HasQuietUninstall = $hasQuiet; WingetId = $wingetId
                Hives = @($s.Label)
            }) | Out-Null
            if (-not $seen.ContainsKey($dupKey)) { $seen[$dupKey] = $rows[$rows.Count - 1] }
        }
        $hiveStat.Add($st) | Out-Null
    }
    # 口径必须拆开报：键数 / 有 DisplayName 的 / 回退用键名的 / 属性读不到的。
    # 首版这里印过一句"本机实测应约 226"——那是把一次实测的数字硬编码进代码，
    # 换台机器就变成假对照，已删除。
    $named = 0; $fallback = 0
    foreach ($r in $rows) { if ($r.NameSource -eq 'DisplayName') { $named = $named + 1 } else { $fallback = $fallback + 1 } }
    $totalKeys = 0; $totalBad = 0
    foreach ($h in $hiveStat) { $totalKeys = $totalKeys + $h.Keys; $totalBad = $totalBad + $h.Unreadable }
    return [pscustomobject]@{ Rows = $rows; Hives = $hiveStat; Named = $named; FallbackKey = $fallback
                              TotalKeys = $totalKeys; UnreadableKeys = $totalBad }
}

# ---------- 目录共用统计（同一实测目标被多个卸载条目声明 → 体积不可拆分） ----------
function Get-ShareMap {
    param($Rows)
    $map = @{}
    foreach ($r in $Rows) {
        if ([string]::IsNullOrWhiteSpace($r.Location)) { continue }
        $n = Get-NormPath $r.Location
        if ($n.Length -le 3) { continue }
        if ($map.ContainsKey($n)) { $map[$n] = $map[$n] + 1 } else { $map[$n] = 1 }
    }
    return $map
}

if ($script:SelfTest) { return }

# ==================== 主流程 ====================
$sw = [Diagnostics.Stopwatch]::StartNew()

$col = Get-AppRow
$rows = $col.Rows
$share = Get-ShareMap $rows

$measuredBytesTotal = [long]0
$selfBytesTotal     = [long]0
$reasonStat = @{}
$list = New-Object System.Collections.Generic.List[object]
$measuredPaths = @{}
$idx = 0
foreach ($r in $rows) {
    $idx = $idx + 1
    if ($idx % 10 -eq 0) {
        Write-Progress -Activity 'apps.ps1 — 实测 InstallLocation' -Status ("{0} / {1}" -f $idx, $rows.Count) -PercentComplete (100 * $idx / $rows.Count)
    }
    $t = Resolve-InstallTarget -Location $r.Location
    $shareCount = 0
    if (-not [string]::IsNullOrWhiteSpace($t.Path) -and $share.ContainsKey($t.Path)) { $shareCount = $share[$t.Path] }
    $measured = ($t.Status -eq 'measured')

    if ($measured) {
        $measuredBytesTotal += $t.Bytes
        # 同一目录被多个卸载条目声明时（本机实测 Revit 2019 与"Autodesk Revit 2019"同指
        # D:\Revit2019\Revit 2019），按条目累加会把 2.19 GB 数两次。按路径去重才是磁盘实际占用。
        if (-not [string]::IsNullOrWhiteSpace($t.Path) -and -not $measuredPaths.ContainsKey($t.Path)) {
            $measuredPaths[$t.Path] = $t.Bytes
        }
    }
    if ($r.SelfKnown) { $selfBytesTotal += $r.SelfBytes }
    if (-not $measured) {
        if ($reasonStat.ContainsKey($t.Status)) { $reasonStat[$t.Status] = $reasonStat[$t.Status] + 1 } else { $reasonStat[$t.Status] = 1 }
    }

    $v = Get-Verdict -Measured $measured -Real $t.Bytes -SelfKnown $r.SelfKnown -Self $r.SelfBytes -Status $t.Status -ShareCount $shareCount

    $ageInstall = 'unknown'; if ($null -ne $r.InstallDate) { $ageInstall = Get-AgeText $r.InstallDate }
    $ageAct = 'unknown';     if ($t.Newest -ne [DateTime]::MinValue) { $ageAct = Get-AgeText $t.Newest }

    $delta = 0; $hasDelta = ($measured -and $r.SelfKnown)
    if ($hasDelta) { $delta = $t.Bytes - $r.SelfBytes }

    $list.Add([pscustomobject]@{
        name = $r.Name; publisher = $r.Publisher; version = $r.Version
        registry_hives = ($r.Hives -join ',')
        install_location = $r.Location
        location_status = $t.Status
        location_note = $t.Note
        self_reported_kb = $r.SelfKB
        self_reported_bytes = $r.SelfBytes
        self_reported_known = $r.SelfKnown
        measured_bytes = $t.Bytes
        measured_files = $t.Files
        measured = $measured
        last_activity_utc = $(if ($t.Newest -ne [DateTime]::MinValue) { $t.Newest.ToString('o') } else { $null })
        install_date = $(if ($null -ne $r.InstallDate) { $r.InstallDate.ToString('yyyy-MM-dd') } else { $null })
        install_age = $ageInstall
        last_activity_age = $ageAct
        delta_bytes = $delta
        delta_known = $hasDelta
        shares_dir_with = $shareCount
        has_uninstall_string = $r.HasUninstall
        has_quiet_uninstall_string = $r.HasQuietUninstall
        winget_id = $r.WingetId
        verdict_code = $v.Code
        verdict = $v.Text
        listed = $false
    }) | Out-Null
}
Write-Progress -Activity 'apps.ps1 — 实测 InstallLocation' -Completed

# ---------- 排序与筛选 ----------
# 规格：按**实测体积**降序；实测缺失的排后面并标注。
$got = @($list | Where-Object { $_.measured -and ($_.measured_bytes -ge $script:MinBytes -or $_.self_reported_bytes -ge $script:MinBytes) })
$got = @($got | Sort-Object @{Expression = 'measured_bytes'; Descending = $true }, @{Expression = 'name'; Descending = $false })

$selfOnly = @($list | Where-Object { (-not $_.measured) -and $_.self_reported_known -and ($_.self_reported_bytes -ge $script:MinBytes) })
$selfOnly = @($selfOnly | Sort-Object @{Expression = 'self_reported_bytes'; Descending = $true }, @{Expression = 'name'; Descending = $false })

$unknown = @($list | Where-Object { (-not $_.measured) -and (-not $_.self_reported_known) })
$unknown = @($unknown | Sort-Object @{Expression = 'name'; Descending = $false })

$ordered = @($got + $selfOnly)
$omitted = $list.Count - $ordered.Count - $unknown.Count
foreach ($o in $ordered) { $o.listed = $true }

$shortLabel = @{}
$shortLabel['GROWN'] = '自报«实测'
$shortLabel['SHRUNK'] = '自报»实测'
$shortLabel['MATCH'] = '两口径吻合'
$shortLabel['MEASURED-ONLY'] = '只有实测'
$shortLabel['SELF-ONLY'] = '无法实测'
$shortLabel['UNKNOWN'] = '体积未知'

# ---------- 控制台报告 ----------
Write-Output ''
Write-Output '已安装应用体积清单（实测 vs 安装器自报，两个口径并列，不互相替代）'
Write-Output ('注册表读取：' + (($col.Hives | ForEach-Object { ('{0}={1}' -f $_.Label, $_.Keys) }) -join ' ｜ ') +
    ' ｜ 键合计 ' + $col.TotalKeys + '，其中属性读不到而跳过 ' + $col.UnreadableKeys + ' 个')
Write-Output ('清单主体：去重后 ' + $rows.Count + ' 个条目 = 名称取自 DisplayName ' + $col.Named +
    ' 个 ＋ 无 DisplayName 回退用键名 ' + $col.FallbackKey + ' 个（回退项多为 .NET/VC 运行库补丁，不是应用）')

Write-Output ''
Write-Output ('  ' + (Format-Cell '#' 3) + (Format-Cell '应用' 34) + (Format-Cell '实测' 11 $true) + (Format-Cell '自报' 11 $true) +
    (Format-Cell '差值' 12 $true) + (Format-Cell '安装/最近活动' 17) + ' ' + (Format-Cell '判读' 12))
Write-Output ('  ' + ('-' * 106))

$shown = 0
$limit = $Top
if ($limit -lt 1) { $limit = 1 }
for ($i = 0; $i -lt $ordered.Count; $i++) {
    if ($shown -ge $limit) { break }
    $o = $ordered[$i]
    $mt = Get-SizeText $o.measured $o.measured_bytes ($o.measured -and $o.measured_bytes -eq 0)
    $st = Get-SizeText $o.self_reported_known $o.self_reported_bytes ($o.self_reported_known -and $o.self_reported_bytes -eq 0)
    $dt = '  —'
    if ($o.delta_known) {
        $dt = $(if ($o.delta_bytes -lt 0) { '-' } else { '+' }) + (Format-Bytes ([Math]::Abs($o.delta_bytes)))
    }
    $age = $o.install_age + ' / ' + $o.last_activity_age
    $lab = $shortLabel[$o.verdict_code]
    if ([string]::IsNullOrEmpty($lab)) { $lab = $o.verdict_code }
    Write-Output ('  ' + (Format-Cell ([string]($i + 1)) 3) + (Format-Cell $o.name 34) + (Format-Cell $mt 11 $true) +
        (Format-Cell $st 11 $true) + (Format-Cell $dt 12 $true) + ' ' + (Format-Cell $age 17) + ' ' + $lab)
    $detail = '     ' + (Format-Cell ('└ ' + $o.publisher) 30) + ' ' + $o.install_location
    if ($o.shares_dir_with -gt 1) { $detail = $detail + ' ｜ 目录被 ' + $o.shares_dir_with + ' 个条目共用' }
    if (-not $o.has_uninstall_string -and -not $o.has_quiet_uninstall_string) { $detail = $detail + ' ｜ 注册表无卸载入口' }
    Write-Output $detail
    $shown = $shown + 1
}
if ($ordered.Count -gt $shown) { Write-Output ('  …… 其余 ' + ($ordered.Count - $shown) + ' 条见 -Out JSON') }

if ($unknown.Count -gt 0) {
    Write-Output ''
    Write-Output ('体积未知（既无自报值也无法实测，不进入任何回收估算）：' + $unknown.Count + ' 条。例：')
    $n = 0
    foreach ($u in $unknown) {
        if ($n -ge 5) { break }
        Write-Output ('  - ' + $u.name + '  [' + $u.location_status + ']')
        $n = $n + 1
    }
    if ($unknown.Count -gt $n) { Write-Output ('  …… 其余 ' + ($unknown.Count - $n) + ' 条见 -Out JSON') }
}

# ---------- 分账 ----------
$measuredCount = @($list | Where-Object { $_.measured }).Count
$selfCount     = @($list | Where-Object { $_.self_reported_known }).Count
$unmeasured    = $rows.Count - $measuredCount

Write-Output ''
Write-Output '分账（两套口径，含义不同，绝不合并成一个「可释放」）'
$uniqueBytes = [long]0
foreach ($kv in $measuredPaths.GetEnumerator()) { $uniqueBytes += [long]$kv.Value }
Write-Output ('  实测口径：{0} 个应用完成实测，按条目累加 {1}；{2} 个未能实测' -f $measuredCount, (Format-Bytes $measuredBytesTotal), $unmeasured)
if ($uniqueBytes -ne $measuredBytesTotal) {
    Write-Output ('  按实测目录去重后 {0}（少 {1}）：按条目累加会把被多个卸载条目共用的目录重复计入，去重值才接近磁盘实际占用。' -f (Format-Bytes $uniqueBytes), (Format-Bytes ($measuredBytesTotal - $uniqueBytes)))
}
Write-Output ('  自报口径：{0} 个应用有 EstimatedSize，合计 {1}（安装器声明值，未经任何验证）' -f $selfCount, (Format-Bytes $selfBytesTotal))
if ($reasonStat.Count -gt 0) {
    $parts = @()
    foreach ($k in ($reasonStat.Keys | Sort-Object)) { $parts += ('{0}={1}' -f $k, $reasonStat[$k]) }
    Write-Output ('  未能实测的原因分布：' + ($parts -join ' ｜ '))
}
$growCount  = @($list | Where-Object { $_.verdict_code -eq 'GROWN' }).Count
$shrinkCount = @($list | Where-Object { $_.verdict_code -eq 'SHRUNK' }).Count
Write-Output ('  双口径显著分歧：自报远小于实测 {0} 个 ｜ 实测远小于自报 {1} 个' -f $growCount, $shrinkCount)

Write-Output ''
Write-Output '可安全回收：0 字节。'
Write-Output '  本脚本不产生任何「可安全回收」项。卸载应用不是释放空间的安全操作：'
Write-Output '  卸载由厂商卸载器决定它会移除什么，可能带走你的配置、插件或共享运行库，'
Write-Output '  且上表列出的实测体积里包含共享组件与运行期数据，卸载并不必然回收全部。'
Write-Output '需你自己决定：上面列出的应用是否不再使用。若决定卸载，请由你自己执行，本脚本不会运行任何卸载程序：'
Write-Output '  · 设置 → 应用 → 安装的应用（按大小排序后逐条确认）'
$wingetRows = @($list | Where-Object { $_.winget_id })
if ($wingetRows.Count -gt 0) {
    Write-Output ('  · 注册表带有 winget 包标识的 {0} 个应用可用官方命令，例：winget uninstall --id {1}' -f $wingetRows.Count, $wingetRows[0].winget_id)
}
Write-Output '  · 需要保留资料的应用，先看它的用户数据目录（通常不在 InstallLocation 下），别指望卸载会替你清干净。'

$sw.Stop()
Write-Output ''
Write-Output ('耗时 {0:N1} 秒 ｜ 全程只读：无删除、无卸载调用、无注册表写入。' -f ($sw.Elapsed.TotalSeconds))
Write-Output '脚注：「实测体积与安装器自报体积并列」的玩法源自另一款同名产品 roomy-62r.pages.dev 的 Roomy（Proprietary）'
Write-Output '       对外描述的可观察行为，**不是 krezio/roomy 的实现**；krezio/roomy 只用这三处卸载注册表做残留交叉验证'
Write-Output '       （LeftoverFinder.InstalledNames），代码里没有应用体积清单。本脚本的遍历复用本 skill guard.ps1 的 Measure-Tree。'

# ---------- JSON ----------
if (-not [string]::IsNullOrWhiteSpace($Out)) {
    $report = [pscustomobject]@{
        scanned_at  = (Get-Date).ToUniversalTime().ToString('o')
        parameters  = [pscustomobject]@{ top = $Top; min_size_mb = $MinSizeMB }
        readonly_contract = 'no-uninstall; no-uninstallstring-execution; no-registry-write; traversal-reuses-guard.ps1-Measure-Tree; never-follows-reparse-points'
        registry_sources = @($col.Hives | ForEach-Object { [pscustomobject]@{ label = $_.Label; path = $_.Path; present = $_.Present; keys = $_.Keys; unreadable = $_.Unreadable } })
        app_count = $rows.Count
        measured_count = $measuredCount
        unmeasured_count = $unmeasured
        measured_bytes_total = $measuredBytesTotal
        measured_bytes_unique = $uniqueBytes
        measured_dirs_unique = $measuredPaths.Count
        self_reported_bytes_total = $selfBytesTotal
        unmeasured_reasons = $reasonStat
        verdict_counts = [pscustomobject]@{ grown = $growCount; shrunk = $shrinkCount; match = @($list | Where-Object { $_.verdict_code -eq 'MATCH' }).Count; measured_only = @($list | Where-Object { $_.verdict_code -eq 'MEASURED-ONLY' }).Count; self_only = @($list | Where-Object { $_.verdict_code -eq 'SELF-ONLY' }).Count; unknown = $unknown.Count }
        omitted_below_min = $omitted
        listed = $ordered
        unknown_size = $unknown
        safe_to_reclaim_bytes = 0
        safe_to_reclaim_note = '本脚本不产生可安全回收项：卸载应用不属于安全释放空间的操作。'
        official_uninstall_paths = @('设置 → 应用 → 安装的应用', 'winget uninstall --id <包 Id>')
        provenance_note = '实测体积 vs 安装器自报体积并列：源自另一款同名产品 roomy-62r.pages.dev 的 Roomy（Proprietary）对外描述的可观察行为，不是 krezio/roomy 的实现；krezio/roomy（MIT）仅用 LeftoverFinder.InstalledNames() 读这三处卸载注册表做残留交叉验证，无应用体积清单。'
        elapsed_seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Out -Encoding UTF8
    Write-Output ("apps -> {0}" -f $Out)
}

