<#
dupes.ps1 — 重复文件检测。全程只读：没有任何删除、移动、改名调用。

用法：
  powershell -NoProfile -ExecutionPolicy Bypass -File dupes.ps1 -Path C:\Users\me\Downloads -MinSize 10 -Groups
  ... -Path A,B -Out stage_dupes.json                    # 只出候选组，items 为空
  ... -Path A -Out stage_dupes.json -Keep C:\a\keep.bin  # 你指定保留者后才产生待删条目
  多根请写成逗号串（-Path "A,B"）：用 -File 调用时 PowerShell 不会展开空格分隔的多值，
  实测会把第二个根串到后面的参数上。脚本自己按逗号拆，且只在每段都是存在的路径时才拆。

三级收敛（逐级缩小候选，成本按序上升）：
  L1 同 size 才进下一级（相同内容是同尺寸的必要条件）
  L2 partial hash = SHA256(前 64KB || 后 64KB || 总长度)，流式读，绝不整文件进内存
  L3 full hash = SHA256(全量, 8MB 缓冲) —— 一致才判为重复组

来源标注（必须保留）：
  本脚本的功能**不是 krezio/roomy 的实现**——那份代码的 13 个类别里根本没有去重功能。
  它源自另一款同名产品（roomy-62r.pages.dev 的 Roomy，Proprietary）**对外描述的可观察行为**：
  「size → partial hash → full hash 三级收敛、按浪费空间分组、用户先选定保留哪一份才允许 stage」。
  这里只把它当作**设计参考**，不是逆向所得，也不声称与该产品代码一致。

护栏复用：guard.ps1（dot-source，不修改）。
硬链接：**未处理**，见 $limitations 输出，不得当作支持。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]] $Path,
    [double]   $MinSize = 10,          # MB
    [switch]   $Groups,                # 打印每组明细（全路径 / 体积 / 修改时间）
    [string]   $Out = '',              # stage.json 兼容结构，供 clean.ps1 使用
    [string[]] $Keep                   # 每组你选定保留的那一份（绝对路径）
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guard.ps1')

$minBytes = [long][Math]::Round($MinSize * 1MB)
if ($minBytes -lt 1) { $minBytes = 1 }

# ---------- 扫描根归一化 ----------
# 实测坑：用 `powershell.exe -File` 传多根时，PowerShell 不会把 'A B' 或 'A,B' 展开成
# [string[]] 的多个元素——多余的值会串到后面的位置参数上（本机实测：第二根被绑给了 -Out，
# 于是 Set-Content 试图把 JSON 写进那个目录，报 UnauthorizedAccessException）。
# 这里自己拆：仅当逗号切出的**每一段都是存在的路径**时才拆，避免误伤名字里含逗号的单个路径。
$roots = New-Object System.Collections.Generic.List[string]
foreach ($rawIn in $Path) {
    $one = ([string]$rawIn).Trim('"', ' ')
    if ($one.Length -eq 0) { continue }
    if ($one.IndexOf(',') -ge 0) {
        $parts  = $one.Split(',')
        $allOk  = $true
        if ($parts.Count -lt 2) { $allOk = $false }
        foreach ($q in $parts) {
            $qq = $q.Trim().Trim('"')
            if ($qq.Length -eq 0) { $allOk = $false; break }
            if (-not (Test-Path -LiteralPath $qq)) { $allOk = $false; break }
        }
        if ($allOk) { foreach ($q in $parts) { $roots.Add($q.Trim().Trim('"')) }; continue }
    }
    $roots.Add($one)
}

$limitations = @(
    '未处理硬链接：同内容的多个硬链接会被判成两个重复文件（实际只占一份空间，删掉任一个也不会释放空间）。',
    'PowerShell 5.1 下无法可靠识别硬链接：GetFinalPathNameByHandle 对多名字文件返回哪一个名字由文件系统决定，因此不做猜测、也不声称支持。',
    '未验证：与 clean.ps1 的 stage.json 兼容性。clean.ps1 目前尚不存在，字段按 scan.ps1 的 items 约定对齐。',
    '超大文件的 L3 全量哈希是主要成本（每个候选读一遍全文）；候选极多时请分批按目录跑。',
    '只比较文件内容，不判断归属与用途：模板、安装包副本、同一文档的多份保存都可能是有意保留的，请逐项看过再选保留者。'
)
$errors = New-Object System.Collections.Generic.List[string]
$skipReparse = 0
$skipDotNet  = 0
$totalBytesConsidered = [long]0

Write-Output ('重复文件检测（只读）：根 {0} 个 ｜ 阈值 ≥ {1} MB ｜ 同尺寸 → 首尾 64KB 指纹 → 全量 SHA-256' -f $roots.Count, $MinSize)

# ---------- 哈希工具 ----------
function Get-DigestHex {
    param([byte[]] $Hash)
    return [System.BitConverter]::ToString($Hash).Replace('-', '').ToLowerInvariant()
}

# L2：前 64KB + 后 64KB + 总长度。分段流式读，不做整文件读取。
function Get-PartialFingerprint {
    param([string] $FilePath, [long] $Size)
    $fs = New-Object System.IO.FileStream ($FilePath, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite, 65536)
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try {
            $edge = 65536
            $headLen = $edge
            if ($Size -lt $headLen) { $headLen = [int]$Size }
            if ($headLen -gt 0) {
                $buf = New-Object byte[] $headLen
                $got = 0
                while ($got -lt $headLen) {
                    $n = $fs.Read($buf, $got, $headLen - $got)
                    if ($n -le 0) { break }
                    $got += $n
                }
                if ($got -gt 0) { [void]$sha.TransformBlock($buf, 0, $got, $null, 0) }
            }
            if ($Size -gt 0) {
                $tailLen = $edge
                if ($Size -lt $tailLen) { $tailLen = [int]$Size }
                [void]$fs.Seek(($Size - $tailLen), [System.IO.SeekOrigin]::Begin)
                $tb = New-Object byte[] $tailLen
                $g2 = 0
                while ($g2 -lt $tailLen) {
                    $n2 = $fs.Read($tb, $g2, $tailLen - $g2)
                    if ($n2 -le 0) { break }
                    $g2 += $n2
                }
                if ($g2 -gt 0) { [void]$sha.TransformBlock($tb, 0, $g2, $null, 0) }
            }
            $lenBytes = [System.BitConverter]::GetBytes($Size)
            [void]$sha.TransformBlock($lenBytes, 0, 8, $null, 0)
            $nothing = New-Object byte[] 0
            [void]$sha.TransformFinalBlock($nothing, 0, 0)
            return Get-DigestHex $sha.Hash
        } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
}

# L3：全量 SHA-256，8MB 缓冲（缓冲区大小，不是把文件读进内存）。
function Get-FullDigest {
    param([string] $FilePath)
    $fs = New-Object System.IO.FileStream ($FilePath, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite, (8 * 1024 * 1024))
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { return Get-DigestHex $sha.ComputeHash($fs) } finally { $sha.Dispose() }
    } finally { $fs.Dispose() }
}

# ---------- L0：枚举（不跟随链接、跳过 .net） ----------
# 跳过 .net 对齐上游 FileOps.cs:19-24：单文件 .NET 应用正从该目录加载文件，
# 一旦把它的内容算进重复组，后续 stage 就可能在程序运行时要它的文件时把副本送走。
$bySize = @{}
$meta   = @{}
$fileCount = 0

foreach ($raw in $roots) {
    $norm = Get-NormPath $raw
    if ([string]::IsNullOrEmpty($norm)) { $errors.Add("跳过根：'$raw' 无法解析为路径"); continue }
    if ($norm.Length -le 3) { $errors.Add("跳过根：'$raw' 是盘符根或过短路径"); continue }
    if (-not (Test-Path -LiteralPath $norm)) { $errors.Add("跳过根：'$raw' 不存在"); continue }

    $rootItem = Get-Item -LiteralPath $norm -Force
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        $errors.Add("跳过根：'$raw' 本身是链接点（junction/symlink），绝不穿过链接枚举。"); continue
    }
    if ((Split-Path $norm -Leaf) -eq '.net') {
        $errors.Add("跳过根：'$raw' 是 .net 运行时解包目录，不参与去重。"); continue
    }

    if ($rootItem.PSIsContainer) {
        $stack = New-Object System.Collections.Stack
        $rootDi = New-Object System.IO.DirectoryInfo $norm
        $stack.Push($rootDi)
        while ($stack.Count -gt 0) {
            $di = [System.IO.DirectoryInfo] $stack.Pop()
            $children = $null
            try { $children = @($di.EnumerateFileSystemInfos()) }
            catch { $errors.Add("无法读取目录 '$($di.FullName)'：$($_.Exception.Message)"); continue }
            foreach ($si in $children) {
                if (($si.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $skipReparse++; continue }
                if ($si -is [System.IO.DirectoryInfo]) {
                    if ($si.Name -eq '.net') { $skipDotNet++; continue }
                    $stack.Push([System.IO.DirectoryInfo] $si)
                    continue
                }
                $fi = [System.IO.FileInfo] $si
                if ($fi.Length -lt $minBytes) { continue }
                $fp = $fi.FullName
                if (-not $bySize.ContainsKey($fi.Length)) { $bySize[$fi.Length] = @() }
                $bySize[$fi.Length] += $fp
                if (-not $meta.ContainsKey($fp)) {
                    $meta[$fp] = [pscustomobject]@{ Size = $fi.Length; Write = $fi.LastWriteTimeUtc }
                    $fileCount++
                    $totalBytesConsidered += $fi.Length
                }
            }
        }
    } else {
        if ($rootItem.Length -ge $minBytes) {
            $fp = $rootItem.FullName
            $bySize[$rootItem.Length] = @($fp)
            $meta[$fp] = [pscustomobject]@{ Size = $rootItem.Length; Write = $rootItem.LastWriteTimeUtc }
            $fileCount++
            $totalBytesConsidered += $rootItem.Length
        }
    }
}

$sizeGroupsMulti = 0
$toL2 = 0
foreach ($k in $bySize.Keys) { if ($bySize[$k].Count -ge 2) { $sizeGroupsMulti++; $toL2 += $bySize[$k].Count } }
Write-Output ('L1 size 分组：纳入 {0} 个文件（≥ {1} MB）｜ 尺寸桶 {2} 个，其中多成员桶 {3} 个 → 进入 L2 共 {4} 个文件 ｜ 跳过链接项 {5} ｜ 跳过 .net 目录 {6}' -f `
    $fileCount, $MinSize, $bySize.Count, $sizeGroupsMulti, $toL2, $skipReparse, $skipDotNet)
if ($sizeGroupsMulti -eq 0) {
    Write-Output '没有同尺寸的文件对，无需计算哈希。未发现重复组。'
}

# ---------- L1 → L2：partial hash ----------
$byPartial = @{}
$partialCount = 0
foreach ($k in $bySize.Keys) {
    $list = $bySize[$k]
    if ($list.Count -lt 2) { continue }
    foreach ($fp in $list) {
        $partialCount++
        try { $ph = Get-PartialFingerprint -FilePath $fp -Size ([long]$k) }
        catch { $errors.Add("部分哈希失败 '$fp'：$($_.Exception.Message)"); continue }
        $key = [string]$k + '|' + $ph
        if (-not $byPartial.ContainsKey($key)) { $byPartial[$key] = @() }
        $byPartial[$key] += $fp
    }
}
$bySize = $null

$partialMulti = 0
$toL3 = 0
foreach ($k in $byPartial.Keys) { if ($byPartial[$k].Count -ge 2) { $partialMulti++; $toL3 += $byPartial[$k].Count } }
Write-Output ('L2 partial hash：读算 {0} 个文件（每个只读首尾各 64KB + 总长度，不整文件入内存）｜ 指纹多成员桶 {1} 个 → 进入 L3 共 {2} 个文件' -f `
    $partialCount, $partialMulti, $toL3)

# ---------- L2 → L3：full hash ----------
$byFull = @{}
$fullCount = 0
foreach ($k in $byPartial.Keys) {
    $list = $byPartial[$k]
    if ($list.Count -lt 2) { continue }
    $idx = 0
    foreach ($fp in $list) {
        $idx++
        $pct = [int][Math]::Floor(100 * $idx / $list.Count)
        Write-Progress -Activity 'L3 全量 SHA-256' -Status (Split-Path $fp -Leaf) -PercentComplete $pct
        try { $fh = Get-FullDigest -FilePath $fp }
        catch { $errors.Add("全量哈希失败 '$fp'：$($_.Exception.Message)"); continue }
        $fk = $k + '|' + $fh
        if (-not $byFull.ContainsKey($fk)) { $byFull[$fk] = @() }
        $byFull[$fk] += $fp
        $fullCount++
    }
}
Write-Progress -Activity 'L3 全量 SHA-256' -Completed
$byPartial = $null
$fullMulti = 0
foreach ($k in $byFull.Keys) { if ($byFull[$k].Count -ge 2) { $fullMulti++ } }
Write-Output ('L3 全量 SHA-256：读算 {0} 个文件 → 内容逐字节相同的重复组 {1} 个' -f $fullCount, $fullMulti)

# ---------- 组装配 ----------
$keepSet = @{}
$keepUsed = @{}
if ($Keep) { foreach ($p in $Keep) { $keepSet[(Get-NormPath $p)] = $true } }

$dupGroups = New-Object System.Collections.Generic.List[object]
$gi = 0
foreach ($k in $byFull.Keys) {
    $list = $byFull[$k]
    if ($list.Count -lt 2) { continue }
    $gi++
    $size = [long]($k.Split('|')[0])
    $digest = $k.Split('|')[1]

    $files = New-Object System.Collections.Generic.List[object]
    $protectedCount = 0
    foreach ($fp in $list) {
        $blocked = $false
        $why = ''
        try {
            [void] (Test-PathGuard -Path $fp)
        } catch {
            $blocked = $true
            $why = $_.Exception.Message
            $protectedCount++
        }
        $w = $meta[$fp].Write
        $files.Add([pscustomobject]@{
            path        = $fp
            size        = $size
            size_text   = (Format-Bytes $size)
            mtime_utc   = $w.ToString('o')
            mtime_local = $w.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
            age         = (Get-AgeText $w)
            protected   = $blocked
            guard       = $why
            suggested_keep = $false
            selected_keep  = $false
            to_delete      = $false
        })
    }

    # 建议保留者：修改时间最早的一份（最像「原件」）。**仅是建议**，脚本不替你决定。
    $sugg = $null
    foreach ($f in $files) { if ($null -eq $sugg) { $sugg = $f }; if ($f.mtime_utc -lt $sugg.mtime_utc) { $sugg = $f } }
    if ($null -ne $sugg) { $sugg.suggested_keep = $true }

    # 用户选定的保留者落位：只有匹配到本组路径时才产生待删条目；一组最多一个保留者。
    $keepHit = $null
    foreach ($f in $files) {
        $np = Get-NormPath $f.path
        if ($keepSet.ContainsKey($np)) { $keepHit = $f; break }
    }
    if ($null -ne $keepHit) {
        $keepHit.selected_keep = $true
        $keepUsed[$np] = $true
        # 禁区路径永不置 to_delete —— 宁可少给一条候选，也不给一个 clean.ps1 执行不了的承诺。
        foreach ($f in $files) { if (($f -ne $keepHit) -and (-not $f.protected)) { $f.to_delete = $true } }
    }

    $dupGroups.Add([pscustomobject]@{
        id             = $gi
        size           = $size
        size_text      = (Format-Bytes $size)
        file_count     = $files.Count
        wasted_bytes   = [long]($size * ($files.Count - 1))
        wasted_text    = (Format-Bytes ($size * ($files.Count - 1)))
        sha256         = $digest
        protected_count = $protectedCount
        files          = $files
        suggested_keep = $(if ($null -ne $sugg) { $sugg.path } else { '' })
        selected_keep  = $(if ($null -ne $keepHit) { $keepHit.path } else { '' })
        paths          = $files.path
    })
}

# -Keep 写了却没匹配上任何组的路径必须说出来：静默忽略等于悄悄改变删除范围。
if ($Keep) {
    $unused = @()
    foreach ($p in $Keep) {
        $npk = Get-NormPath ([string]$p)
        if (-not $keepUsed.ContainsKey($npk)) { $unused += ([string]$p) }
    }
    if ($unused.Count -gt 0) {
        $errors.Add('-Keep 中这些路径没有匹配到任何重复组（拼错，或它本身没成组），已忽略：' + ($unused -join ' ; '))
    }
}

$ordered = @($dupGroups | Sort-Object wasted_bytes -Descending)
$totalWaste = [long]0
$deletableBytes = [long]0
$protectedFiles = 0
foreach ($g in $ordered) {
    $totalWaste += $g.wasted_bytes
    foreach ($f in $g.files) {
        if ($f.protected) { $protectedFiles++ }
        if ($f.to_delete) { $deletableBytes += $f.size }
    }
}

# ---------- 控制台报告 ----------
Write-Output ''
Write-Output ('重复组：{0} 个 ｜ 潜在浪费（每组除一份外全部送出）{1} ｜ 受保护路径 {2} 个' -f `
    $ordered.Count, (Format-Bytes $totalWaste), $protectedFiles)
if ($ordered.Count -eq 0) { Write-Output '未发现重复组。' }

if ($Groups) {
    foreach ($g in $ordered) {
        Write-Output ''
        Write-Output ('#{0} 每个 {1} ｜ {2} 份 ｜ 浪费 {3} ｜ SHA-256 {4}' -f $g.id, $g.size_text, $g.file_count, $g.wasted_text, $g.sha256.Substring(0, 16))
        foreach ($f in $g.files) {
            $tag = ' '
            if ($f.suggested_keep) { $tag = '建' }
            if ($f.selected_keep)  { $tag = '留' }
            if ($f.to_delete)      { $tag = '删' }
            if ($f.protected)      { $tag = '禁' }
            Write-Output ('   [{0}] {1}  {2}  改于 {3}（{4}）' -f $tag, $f.size_text, $f.path, $f.mtime_local, $f.age)
            if ($f.protected) {
                Write-Output ('        ⚠ 该组路径受保护，本 skill 不会提议删除：' + $f.guard)
            }
        }
        Write-Output ('   建议保留（仅供参考）：' + $g.suggested_keep)
        if ($g.protected_count -gt 0) {
            Write-Output ('   本组受保护路径 {0} 个：这些位置在 guard.ps1 的禁区里，不会进入删除清单。' -f $g.protected_count)
        }
        if ($g.selected_keep -eq '') {
            Write-Output '   待你决定：用 -Keep 指定本组保留的那一份，未指定前本组不产生任何待删条目。'
        }
    }
} else {
    Write-Output '（加 -Groups 打印每组明细；加 -Out 写候选组 JSON；加 -Keep 指定保留者才产生待删条目）'
}

Write-Output ''
foreach ($l in $limitations) { Write-Output ('局限：' + $l) }
if ($errors.Count -gt 0) {
    Write-Output ''
    Write-Output ('告警 {0} 条（前 8 条）：' -f $errors.Count)
    $i = 0
    foreach ($e in $errors) { $i++; if ($i -gt 8) { break } ; Write-Output ('  - ' + $e) }
}

# ---------- stage.json ----------
if ($Out) {
    $Out = ([string]$Out).Trim('"', ' ')
    # 防呆：-Out 指到已存在的目录时，Set-Content 会抛一句看不出根因的 UnauthorizedAccessException
    # （本机实测：那是多根串位造成的，见上面的扫描根归一化）。这里把话说清楚。
    if (Test-Path -LiteralPath $Out -PathType Container) {
        throw "拒绝写入：-Out '$Out' 是一个目录，请给具体的 .json 文件名。"
    }
    $outParent = Split-Path $Out -Parent
    if ($outParent -and -not (Test-Path -LiteralPath $outParent)) {
        throw "拒绝写入：-Out 的父目录 '$outParent' 不存在。"
    }
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($g in $ordered) {
        foreach ($f in $g.files) {
            if (-not $f.to_delete) { continue }
            if ($f.protected) { continue }
            $items.Add([pscustomobject]@{
                Category = 'duplicates'
                Name     = Split-Path $f.path -Leaf
                Path     = $f.path
                Bytes    = $f.size
                Files    = 1
                Newest   = $f.mtime_utc
                Tier     = 'Check'
                Default  = $false
                Reason   = ('重复组 #{0}：与保留者「{1}」全量 SHA-256 相同（{2}）。删除由 clean.ps1 送回收站，清空回收站后空间才真正释放。' -f `
                    $g.id, (Split-Path $g.selected_keep -Leaf), $g.size_text)
                Action   = 'Recycle'
                DupGroup = $g.id
                DupKept  = $g.selected_keep
            })
        }
    }
    $stage = [pscustomobject]@{
        kind             = 'disk-space-review/dupes'
        generated_at     = (Get-Date).ToUniversalTime().ToString('o')
        roots            = $roots
        min_size_mb      = $MinSize
        thresholds       = @{ partial_window_bytes = 65536; full_buffer_bytes = (8 * 1024 * 1024) }
        group_count      = $ordered.Count
        protected_files  = $protectedFiles
        total_waste_bytes = $totalWaste
        deletable_bytes  = $deletableBytes
        limitations      = $limitations
        warnings         = $errors.ToArray()
        groups           = $ordered
        items            = $items
        items_note       = $(if ($items.Count -gt 0) {
            'items 只包含你在 -Keep 中指定保留者之后剩下的副本；本脚本不替你挑保留者。'
        } else {
            'items 为空：重复文件必须你先选定每组保留者（-Keep 绝对路径）才允许进入 stage；脚本不替你挑。'
        })
    }
    $stage | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Out -Encoding UTF8
    Write-Output ('stage -> ' + $Out + ' （候选组 ' + $ordered.Count + ' 个，待删条目 ' + $items.Count + ' 条）')
}
