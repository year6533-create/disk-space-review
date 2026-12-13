<#
_test_dupes.ps1 — dupes.ps1 的实测夹具与断言。只在临时目录与本次自建的演示目录里造文件。
构造：
  A  pair1：两个内容完全相同的 1MB 文件              → 必须成组
  B  pair2：尺寸相同、内容从头就不同                → 必须被 L2 partial hash 排除
  C  pair3：前 64KB 相同、末 64KB 不同               → 必须被 L2 partial hash 排除（三级设计的意义）
  D  pair4：前 64KB 与后 64KB 都相同、只中段 1 字节不同 → L2 放过，必须由 L3 full hash 排除
  E  junction：inside\link → outside，outside 内放同内容哨兵 → 哨兵不得出现在任何结果里
  F  .net 目录：dn\.net\app\dup.bin 与 dn\bin\dup.bin 同名同内容 → 不得跨 .net 配对
  G  禁区演示：两个相同文件落在 %USERPROFILE%\Documents 子树内 → 必须成组但标注「受保护」，不得被悄悄剔除
用法：powershell -NoProfile -ExecutionPolicy Bypass -File _test_dupes.ps1 [-Leave]
#>
param([switch] $Leave)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$dupes  = Join-Path $PSScriptRoot 'dupes.ps1'
$ps     = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$root   = Join-Path $env:TEMP 'dtest'
$ext    = Join-Path $env:TEMP 'dtest_out'     # 链接目标：必须在扫描根之外，否则哨兵是「普通文件」而非链接证据
$json   = Join-Path $env:TEMP 'dtest_stage.json'
$json2  = Join-Path $env:TEMP 'dtest_stage_keep.json'
# 禁区演示目录：本次自建的临时目录，位于 MyDocuments 子树（guard.ps1 的 Tier B 禁区）内。
# B20 修正：旧写法在 Documents 下建三层目录壳、收尾只删最内层——在真实用户目录里留两层空壳。
# 现在直接建在 MyDocuments 根（同样是 Tier B 禁区），收尾整目录删除。
$proot  = Join-Path ([Environment]::GetFolderPath('MyDocuments')) '_dupes_protect_demo'
$protectJson = Join-Path $env:TEMP 'dtest_protect.json'
$sz = 1048576              # 1 MB

if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
if (Test-Path -LiteralPath $proot) { Remove-Item -LiteralPath $proot -Recurse -Force -ErrorAction SilentlyContinue }
if (Test-Path -LiteralPath $ext) { Remove-Item -LiteralPath $ext -Recurse -Force }
foreach ($d in @('pair1', 'pair2', 'pair3', 'pair4', 'inside', 'dn\bin', 'dn\.net\app')) {
    New-Item -ItemType Directory -Path (Join-Path $root $d) -Force | Out-Null
}
New-Item -ItemType Directory -Path $ext -Force | Out-Null
# B21 同族原则：环境事实不得当恒真断言。受限沙箱（如 DSH 只放行工作区）写不进 Documents 根，
# 此时 Q 组显式 SKIP——不伪造通过，也不把环境差异算成代码失败。
# B21 同族原则：受限环境写不进 Documents 根时 Q 组如实 SKIP，不伪造通过也不误报失败。
$script:ProtectEnabled = $true
try { New-Item -ItemType Directory -Path $proot -Force -ErrorAction Stop | Out-Null }
catch {
    $script:ProtectEnabled = $false
    Write-Output ('NOTE: 当前环境无法在 Documents 根建禁区演示目录（' + $_.Exception.Message.Split("`n")[0] + '）——Q 组本轮跳过，不计通过。')
}
foreach ($f in @($json, $json2, $protectJson)) { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }

$rng = New-Object System.Random 20261213
function New-RandBytes { param([int]$N) $b = New-Object byte[] $N; $rng.NextBytes($b); return $b }

# --- A：完全相同的两个 1MB 文件
$dup = New-RandBytes $sz
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair1\a1.bin'), $dup)
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair1\a2.bin'), $dup)

# --- B：同尺寸、内容从头就不同
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair2\b1.bin'), (New-RandBytes $sz))
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair2\b2.bin'), (New-RandBytes $sz))

# --- C：前 64KB 相同（实际前 1MB-64KB 都相同），只有最后 64KB 不同
$c1 = New-RandBytes $sz
$c2 = New-Object byte[] $sz
[Array]::Copy($c1, 0, $c2, 0, ($sz - 65536))
$tail = New-RandBytes 65536
[Array]::Copy($tail, 0, $c2, ($sz - 65536), 65536)
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair3\c1.bin'), $c1)
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair3\c2.bin'), $c2)

# --- D：首 64KB 与末 64KB 完全相同，只有正中间 1 字节不同 → 只有 full hash 拦得住
$d1 = New-RandBytes $sz
$d2 = New-Object byte[] $sz
[Array]::Copy($d1, 0, $d2, 0, $sz)
$mid = [int]($sz / 2)
$d2[$mid] = ($d1[$mid] -bxor 0xFF)
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair4\d1.bin'), $d1)
[System.IO.File]::WriteAllBytes((Join-Path $root 'pair4\d2.bin'), $d2)

# --- E：junction + 哨兵。哨兵与 inside\anchor.bin 逐字节相同：
#     若跟进链接，anchor 就会与 link\sentinel.bin 成组出现在结果里。
$anchor = New-RandBytes $sz
[System.IO.File]::WriteAllBytes((Join-Path $root 'inside\anchor.bin'), $anchor)
New-Item -ItemType Directory -Path $ext -Force | Out-Null
[System.IO.File]::WriteAllBytes((Join-Path $ext 'sentinel.bin'), $anchor)
$mk = & cmd /c mklink /J (Join-Path $root 'inside\link') $ext 2>&1
Write-Output ('mklink /J -> ' + ($mk -join ' '))
$li = Get-Item -LiteralPath (Join-Path $root 'inside\link') -Force
Write-Output ('inside\link attributes = ' + $li.Attributes)

# --- F：.net 目录内的同名同内容文件
$dnA = New-RandBytes $sz
[System.IO.File]::WriteAllBytes((Join-Path $root 'dn\bin\dup.bin'), $dnA)
[System.IO.File]::WriteAllBytes((Join-Path $root 'dn\.net\app\dup.bin'), $dnA)

# --- G：禁区（Documents 子树）里放两个相同文件
$pd = New-RandBytes $sz
if ($script:ProtectEnabled) {
    [System.IO.File]::WriteAllBytes((Join-Path $proot 'p1.bin'), $pd)
    [System.IO.File]::WriteAllBytes((Join-Path $proot 'p2.bin'), $pd)
}

Write-Output ''
Write-Output '=== 夹具清单 ==='
Get-ChildItem -LiteralPath $root -Recurse -Force | ForEach-Object {
    $kind = 'F'
    $len  = [string]0
    if ($_.PSIsContainer) { $kind = 'D' } else { $len = [string]$_.Length }
    $re = ''
    if (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { $re = ' [REPARSE]' }
    Write-Output ('  {0} {1,10}  {2}{3}' -f $kind, $len, $_.FullName.Substring($root.Length + 1), $re)
}
Write-Output '  --- 扫描根之外的链接目标（dupes.ps1 只扫 $root，不该看到这些）---'
Get-ChildItem -LiteralPath $ext -Recurse -Force | ForEach-Object {
    Write-Output ('  F {0,10}  {1}' -f [string]$_.Length, $_.FullName)
}

$fail = New-Object System.Collections.Generic.List[string]
function Assert-True { param([bool]$Cond, [string]$What)
    if ($Cond) { Write-Output ('  PASS  ' + $What) } else { Write-Output ('  FAIL  ' + $What); $fail.Add($What) } }

function Invoke-Dupes {
    param([string]$ScanRoot, [string[]]$Extra, [string]$Tag)
    $argv = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $dupes,
              '-Path', $ScanRoot, '-MinSize', '1', '-Groups')
    if ($Extra) { $argv = $argv + $Extra }
    # 标题必须走宿主输出：Write-Output 会混进返回值，让 $out1 变成「字符串 + 嵌套数组」，
    # 之后 `-match` 对嵌套数组整体只求值一次，断言计数就全错了（实测踩过）。
    $Host.UI.WriteLine('')
    $Host.UI.WriteLine('=== 运行 ' + $Tag + ' ===')
    $Host.UI.WriteLine('命令： powershell.exe -NoProfile -ExecutionPolicy Bypass -File dupes.ps1 -Path ' + $ScanRoot + ' -MinSize 1 -Groups ' + ($Extra -join ' '))
    # 收全量再过滤。绝不对原生命令用 `| Select-Object -First N`。
    $o = & $ps @argv 2>&1
    return ,@($o | ForEach-Object { [string]$_ })
}

$out1 = Invoke-Dupes -ScanRoot $root -Extra @('-Out', $json) -Tag 'PASS-1（不给 -Keep：只出候选组）'
Write-Output '--- 原始输出 ---'
foreach ($l in $out1) { Write-Output $l }

$joined = $out1 -join "`n"
$txtPair1  = @($out1 | Where-Object { $_ -match 'pair1' })
$txtPair2  = @($out1 | Where-Object { $_ -match 'pair2' })
$txtPair3  = @($out1 | Where-Object { $_ -match 'pair3' })
$txtPair4  = @($out1 | Where-Object { $_ -match 'pair4' })
$txtLink   = @($out1 | Where-Object { $_ -match 'inside\\link' })
$txtSent   = @($out1 | Where-Object { $_ -match 'sentinel' })
$txtDotNet = @($out1 | Where-Object { $_ -match '\\\.net\\' })
$txtAnchor = @($out1 | Where-Object { $_ -match 'anchor\.bin' })

Write-Output ''
Write-Output '=== 断言 ==='
Assert-True ($txtPair1.Count -ge 2) ('A 两个相同 1MB 文件成组（pair1 行数=' + $txtPair1.Count + '）')
Assert-True ($txtPair2.Count -eq 0) ('B 同尺寸不同内容未成组（pair2 行数=' + $txtPair2.Count + '）')
Assert-True ($txtPair3.Count -eq 0) ('C 末段不同被 partial hash 排除（pair3 行数=' + $txtPair3.Count + '）')
Assert-True ($txtPair4.Count -eq 0) ('D 中段不同被 full hash 排除（pair4 行数=' + $txtPair4.Count + '）')
Assert-True ($txtAnchor.Count -eq 0) ('E anchor.bin 未成组，说明链接未被跟随（行数=' + $txtAnchor.Count + '）')
Assert-True ($txtLink.Count -eq 0 -and $txtSent.Count -eq 0) ('E 链接路径与哨兵都不出现（link=' + $txtLink.Count + ' sentinel=' + $txtSent.Count + '）')
Assert-True ($txtDotNet.Count -eq 0) ('F 结果里没有 .net 路径（行数=' + $txtDotNet.Count + '）')
Assert-True ($joined -match '未处理硬链接') 'G1 硬链接局限已在输出中如实声明'
Assert-True ($joined -match '待你决定') 'G2 控制台要求用户指定保留者'
Assert-True (Test-Path -LiteralPath $json) 'H 已写出 stage JSON'

$st = $null
if (Test-Path -LiteralPath $json) { $st = Get-Content -LiteralPath $json -Raw | ConvertFrom-Json }
if ($st) {
    Assert-True ($st.group_count -eq 1) ('I JSON 里只有 1 个重复组（实际 ' + $st.group_count + '）')
    $bad = @()
    foreach ($g in $st.groups) { foreach ($p in $g.paths) { if ($p -match 'sentinel|inside\\link|\\\.net\\') { $bad += $p } } }
    Assert-True ($bad.Count -eq 0) ('J JSON 里没有链接/.net 路径（命中 ' + $bad.Count + '）')
    Assert-True ($st.items.Count -eq 0) ('K 未指定保留者时 items 为空（实际 ' + $st.items.Count + '）')
    Assert-True ($st.limitations.Count -ge 3) ('L limitations 字段随 JSON 落盘（' + $st.limitations.Count + ' 条）')
    Assert-True ($st.items_note -match 'items 为空') ('K2 items_note 说明原因：' + $st.items_note)
} else { Assert-True $false 'I/J/K/L 未读到 stage JSON' }

$keepPath = Join-Path $root 'pair1\a1.bin'
$out2 = Invoke-Dupes -ScanRoot $root -Extra @('-Keep', $keepPath, '-Out', $json2) -Tag 'PASS-2（-Keep pair1\a1.bin）'
Write-Output '--- 原始输出（组明细 + stage 行）---'
foreach ($l in @($out2 | Where-Object { $_ -match '^\s*\[|^\s+[#]|^#|stage|建议保留|待你决定' })) { Write-Output $l }
$st2 = $null
if (Test-Path -LiteralPath $json2) { $st2 = Get-Content -LiteralPath $json2 -Raw | ConvertFrom-Json }
if ($st2) {
    Assert-True ($st2.items.Count -eq 1) ('M 指定保留者后只产生 1 条待删（实际 ' + $st2.items.Count + '）')
    Assert-True ($st2.items[0].Path -eq (Join-Path $root 'pair1\a2.bin')) ('N 待删的是另一份 a2.bin（实际 ' + $st2.items[0].Path + '）')
    Assert-True ($st2.items[0].Action -eq 'Recycle') ('O Action=' + $st2.items[0].Action + '（送回收站，不硬删）')
    Assert-True ($st2.items[0].Tier -eq 'Check' -and (-not $st2.items[0].Default)) ('P Tier=' + $st2.items[0].Tier + ' Default=' + $st2.items[0].Default + '（不预选）')
} else { Assert-True $false 'M/N/O/P 未写出 -Keep 的 stage JSON' }

# B21 sibling rule: in restricted envs Q-group is honestly SKIPPED (see NOTE above).
if ($script:ProtectEnabled) {
    $out3 = Invoke-Dupes -ScanRoot $proot -Extra @('-Out', $protectJson, '-Keep', (Join-Path $proot 'p1.bin')) -Tag 'PASS-3（禁区：Documents 子树内的相同文件对）'
    Write-Output '--- 原始输出 ---'
    foreach ($l in $out3) { Write-Output $l }
    $txtProt = @($out3 | Where-Object { $_ -match '受保护' })
    Assert-True ($txtProt.Count -ge 1) ('Q1 禁区组显式标注「受保护」（行数=' + $txtProt.Count + '）')
    $st3 = $null
    if (Test-Path -LiteralPath $protectJson) { $st3 = Get-Content -LiteralPath $protectJson -Raw | ConvertFrom-Json }
    if ($st3) {
        Assert-True ($st3.group_count -eq 1) ('Q2 禁区组没有被悄悄剔除，仍出现在 groups 里（' + $st3.group_count + '）')
        Assert-True ($st3.protected_files -eq 2) ('Q3 protected_files=2（实际 ' + $st3.protected_files + '）')
        Assert-True ($st3.items.Count -eq 0) ('Q4 即便给了 -Keep，禁区路径也不产生待删条目（' + $st3.items.Count + '）')
        } else { Assert-True $false 'Q2/Q3/Q4 未读到禁区 stage JSON' }
} else {
    Write-Output '  SKIP  Q1..Q4 禁区组（环境无法写 Documents 根；见上方 NOTE）'
}

# --- PASS-4：控制组。哨兵与 anchor 逐字节相同，差别只在「扫描根里有没有链接目标」。
#     若这里也不成组，说明 E 的结论是假的（可能内容根本没相同）。
$out4 = Invoke-Dupes -ScanRoot ($root + ',' + $ext) -Tag 'PASS-4（控制组：两根同扫，anchor 与 sentinel 必须成组）'
Write-Output '--- 原始输出（关键行）---'
foreach ($l in @($out4 | Where-Object { $_ -match '^(重复文件检测|L1|重复组|#|   \[)' })) { Write-Output $l }
$txtCtrl = @($out4 | Where-Object { $_ -match 'sentinel\.bin' })
$txtCtrlA = @($out4 | Where-Object { $_ -match 'anchor\.bin' })
Assert-True ($txtCtrl.Count -ge 1 -and $txtCtrlA.Count -ge 1) ('R1 控制组成组：anchor+sentinel 同时出现（sentinel=' + $txtCtrl.Count + ' anchor=' + $txtCtrlA.Count + '）→ 证明 E 的排除来自不跟随链接，而非内容不同')
Assert-True (@($out4 | Where-Object { $_ -match 'inside\\link' }).Count -eq 0) 'R2 多根时链接路径依然不出现（-Path 按逗号拆开仍不跟随）'

# --- PASS-5：-Keep 写错路径时必须有告警，不得静默忽略
$bogus = Join-Path $root 'pair1\does-not-exist.bin'
$out5 = Invoke-Dupes -ScanRoot $root -Extra @('-Keep', $bogus, '-Out', (Join-Path $env:TEMP 'dtest_s5.json')) -Tag 'PASS-5（-Keep 写了不存在的路径）'
$txtWarn = @($out5 | Where-Object { $_ -match '没有匹配到任何重复组' })
Assert-True ($txtWarn.Count -ge 1) ('S1 -Keep 路径无匹配时有显式告警（行数=' + $txtWarn.Count + '）')
if ($txtWarn.Count -ge 1) { foreach ($l in $txtWarn) { Write-Output ('        ' + $l) } }
Remove-Item -LiteralPath (Join-Path $env:TEMP 'dtest_s5.json') -Force -ErrorAction SilentlyContinue

Write-Output ''
if ($fail.Count -eq 0) { Write-Output '=== 断言汇总：全部通过 ===' }
else { Write-Output ('=== 断言汇总：失败 ' + $fail.Count + ' 条 ===') }
foreach ($f in $fail) { Write-Output ('  FAILED: ' + $f) }

if (-not $Leave) {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $proot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $ext -Recurse -Force -ErrorAction SilentlyContinue
    foreach ($f in @($json, $json2, $protectJson)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    Write-Output ('清理：' + $root + ' 剩余=' + (Test-Path -LiteralPath $root) + ' ｜ ' + $proot + ' 剩余=' + (Test-Path -LiteralPath $proot))
} else {
    Write-Output ('保留夹具目录：' + $root + ' 、' + $ext + ' 与 ' + $proot)
}
if ($fail.Count -eq 0) { exit 0 } else { exit 1 }
