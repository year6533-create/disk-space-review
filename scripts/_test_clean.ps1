<#
_test_clean.ps1 — clean.ps1 实测脚本（2026-12-13，lead 放行版）。
运行：powershell -NoProfile -ExecutionPolicy Bypass -File _test_clean.ps1
- guard 的 Tier B 子项/.net 链断言走 Test-PathGuard 直接调用（纯字符串判定，无需真实文件）。
- 真回收只碰 %TEMP% 自造的 <1MB 小文件；产物留在回收站，报告列名，由用户自行处理。
- 红线：不清空 C:/D: 真回收站；Empty 成功路径不真测。
#>
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$script:SwAll = New-Object System.Diagnostics.Stopwatch
$script:SwAll.Start()
. (Join-Path $PSScriptRoot 'guard.ps1')     # 供 guard 层直接断言（Tier B 子项为纯字符串判定）

$script:Pass = 0; $script:Fail = 0; $script:FailList = @()
function Assert([bool]$cond, [string]$what) {
    if ($cond) { Write-Output ('PASS: ' + $what); $script:Pass += 1 }
    else { Write-Output ('FAIL: ' + $what); $script:Fail += 1; $script:FailList += $what }
}
function Assert-Guard([string]$p, [bool]$shouldThrow, [string]$what, [string]$msgPart) {
    $threw = $false; $msg = ''
    try { $null = Test-PathGuard -Path $p } catch { $threw = $true; $msg = $_.Exception.Message }
    $ok = ($threw -eq $shouldThrow)
    if ($ok -and $shouldThrow -and $msgPart) { $ok = ($msg -match $msgPart) }
    $detail = $what + ' [' + $p + '] threw=' + $threw
    if ($shouldThrow -and $threw) { $detail += ' msg~' + $(if ($msg -match $msgPart) { $msgPart } else { ('实际: ' + $msg) }) }
    Assert $ok $detail
}

# ---- 0. 环境与文件完整性 ----
$lang = [string]$ExecutionContext.SessionState.LanguageMode
Assert ($lang -eq 'FullLanguage') ('本进程 LanguageMode=FullLanguage（实际 ' + $lang + '）')
$clean = Join-Path $PSScriptRoot 'clean.ps1'
$b3 = @(Get-Content -LiteralPath $clean -Encoding Byte -TotalCount 3)
Assert ($b3.Count -eq 3 -and $b3[0] -eq 0xEF -and $b3[1] -eq 0xBB -and $b3[2] -eq 0xBF) 'clean.ps1 以 UTF-8 BOM 开头'
$b3t = @(Get-Content -LiteralPath $PSCommandPath -Encoding Byte -TotalCount 3)
Assert ($b3t[0] -eq 0xEF -and $b3t[1] -eq 0xBB -and $b3t[2] -eq 0xBF) '本测试脚本自身以 UTF-8 BOM 开头'

# ---- 1. guard 层直接断言（lead 指令 1：不建真实文件） ----
$docRoot = [Environment]::GetFolderPath('MyDocuments')
Assert-Guard ($docRoot + '\roomy-probe-nonexistent\f.txt') $true 'Tier B 子项（Documents 子树，纯字符串拦截）' '位于禁区'
Assert-Guard 'C:\ProgramData\Package Cache\{74d5e0f4-3c1b-4d2f-9d45-1234567890ab}\installer.msi' $true '具名禁区 Package Cache 子项' '位于禁区'
Assert-Guard $env:APPDATA $true 'Tier A 容器目录本体 %APPDATA%' '容器目录本体'
Assert-Guard ($env:LocalAppData + '\Temp\zz\roomy-nonexistent\.net\app\dup.dll') $true '.net 出现在路径链中层（新 guard）' '\.net'
Assert-Guard 'C:\' $true '盘符根' '盘符根|过短'
Assert-Guard '\\server\share\proj\f.txt' $true 'UNC' 'UNC'
Assert-Guard ($env:LocalAppData + '\Temp') $false 'Temp 本体应放行（容器之下工作）' ''

# ---- 2. 造临时区与假 stage ----
$root = Join-Path $env:TEMP ('roomy-selftest-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $root -Force | Out-Null
$dirA = Join-Path $root 'dirA'
New-Item -ItemType Directory -Path (Join-Path $dirA 'sub') -Force | Out-Null
$old = (Get-Date).AddDays(-5)
$fOld = Join-Path $dirA 'old.bin'
Set-Content -LiteralPath $fOld -Value ('a' * 1200) -Encoding ASCII
(Get-Item -LiteralPath $fOld).LastWriteTime = $old
(Get-Item -LiteralPath $fOld).CreationTime = $old
$fDeep = Join-Path $dirA 'sub\deep.txt'
Set-Content -LiteralPath $fDeep -Value ('b' * 800) -Encoding ASCII
(Get-Item -LiteralPath $fDeep).LastWriteTime = $old
(Get-Item -LiteralPath $fDeep).CreationTime = $old
$fNew = Join-Path $dirA 'new.txt'
Set-Content -LiteralPath $fNew -Value ('n' * 300) -Encoding ASCII        # 现在时间 → temp 年龄闸保留
$fB = Join-Path $root 'fileB.txt'
Set-Content -LiteralPath $fB -Value ('c' * 700) -Encoding ASCII
(Get-Item -LiteralPath $fB).LastWriteTime = $old
(Get-Item -LiteralPath $fB).CreationTime = $old
$keepDir = Join-Path $root 'keepdir'
New-Item -ItemType Directory -Path $keepDir -Force | Out-Null
$fKeep = Join-Path $keepDir 'keepfile.txt'
Set-Content -LiteralPath $fKeep -Value 'must survive' -Encoding ASCII

$items = @()
$items += [pscustomobject]@{ Category='temp'; Name='dirA'; Path=$dirA; Bytes=2000; Files=2; Newest=$null;
    Tier='Safe'; Default=$true; Reason='模拟 temp 条目：仅清一天前的文件。'; Action='Delete' }
$items += [pscustomobject]@{ Category='selftest'; Name='fileB'; Path=$fB; Bytes=700; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='模拟单文件条目。'; Action='Delete' }
$items += [pscustomobject]@{ Category='selftest'; Name='keepme'; Path=$keepDir; Bytes=100; Files=1; Newest=$null;
    Tier='Keep'; Default=$false; Reason='Keep 档模拟。'; Action='Delete' }
$items += [pscustomobject]@{ Category='selftest'; Name='appdata-root'; Path=$env:APPDATA; Bytes=1; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='Tier A 容器目录本体（%APPDATA%）拦截样本。'; Action='Delete' }
$items += [pscustomobject]@{ Category='selftest'; Name='pkg-cache'; Path='C:\ProgramData\Package Cache'; Bytes=1; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='具名禁区样本：guard 修订后 Package Cache 独立成 Tier B。'; Action='Delete' }
$items += [pscustomobject]@{ Category='selftest'; Name='handoff-me'; Path=''; Bytes=0; Files=0; Newest=$null;
    Tier='Check'; Default=$false; Reason='交还 Windows 处理（模拟）。'; Action='Handoff' }
$items += [pscustomobject]@{ Category='recycle-empty'; Name='emptyZ'; Path='Z:\$Recycle.Bin'; Bytes=0; Files=0; Newest=$null;
    Tier='Safe'; Default=$true; Reason='EmptyRecycleBin 条目样本：不带 Confirm 应被拒。'; Action='EmptyRecycleBin' }
$stage = Join-Path $root 'stage.json'
@{ scanned_at=(Get-Date).ToString('o'); elevated=$false; items=$items } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage -Encoding UTF8
$confirmed = $stage + '.confirmed.json'

$selAll = @('-Select', 'temp,selftest,recycle-empty')
$script:LastCode = 0; $script:LastText = ''; $script:LastSecs = 0
function Run-Clean {
    param([string[]]$A)
    # 注意 1：native stderr 经 2>&1 在 Stop 下会被提升为 NativeCommandError 中断测试（实测踩中）。
    # 注意 2：Start-Process -Redirect* 在 DSH 沙箱被拒（命名管道边界，实测 Access is denied）。
    # 结论：用 cmd /c 文件重定向收集两路输出，退出码取 $LASTEXITCODE。
    $outF = Join-Path $root 'last.out'
    $errF = Join-Path $root 'last.err'
    $argStr = '-NoProfile -ExecutionPolicy Bypass -File "' + $clean + '"'
    foreach ($a in $A) { $argStr += ' "' + $a + '"' }
    $sw = New-Object System.Diagnostics.Stopwatch
    $sw.Start()
    $null = @(cmd /c ('powershell.exe ' + $argStr + ' > "' + $outF + '" 2> "' + $errF + '"'))
    $script:LastCode = $LASTEXITCODE
    $sw.Stop()
    $script:LastSecs = [Math]::Round($sw.Elapsed.TotalSeconds, 1)
    Write-Output ('[TIME] Run-Clean(' + (($A | ForEach-Object { [string]$_ }) -join ' ') + ') = ' + $script:LastSecs + 's exit=' + $script:LastCode)
    $o = @(Get-Content -LiteralPath $outF -Encoding UTF8 -ErrorAction SilentlyContinue)
    $e = @(Get-Content -LiteralPath $errF -Encoding UTF8 -ErrorAction SilentlyContinue)
    $script:LastText = (($o + $e) | ForEach-Object { [string]$_ }) -join "`n"
}

# 回收站基线（验证"真进了回收站"；只观测不删除——lead 指令 2）
$curSid = ([Security.Principal.WindowsIdentity]::GetCurrent()).User.Value
$binDir = 'C:\$Recycle.Bin\' + $curSid
$binBaseline = @{}
foreach ($f in @(Get-ChildItem -LiteralPath $binDir -Force -ErrorAction SilentlyContinue)) { $binBaseline[$f.Name] = $true }

# ---- 3. 拒绝项：缺 -Select / 清单不存在 ----
Run-Clean @('-Stage', $stage, '-Apply')
Assert ($script:LastCode -ne 0) ('不带 -Select：退出码非零(' + $script:LastCode + ')')
Assert ($script:LastText -match '必须用 -Select') '不带 -Select：报"必须用 -Select"'
Run-Clean @('-Stage', (Join-Path $root 'nope.json'), '-Select', 'x', '-Apply')
Assert ($script:LastText -match '清单不存在') '清单不存在：结构化拒绝'
Assert (-not (Test-Path -LiteralPath $confirmed)) '以上两轮均未产生 confirmed'

# ---- 4. 演练（不带 -Apply）：零删除 ----
$before = @(Test-Path -LiteralPath $fOld, $fDeep, $fNew, $fB, $fKeep)
Run-Clean (@('-Stage', $stage) + $selAll)
Assert ($script:LastCode -eq 0) ('dry：退出码 0（实际 ' + $script:LastCode + '，' + $script:LastSecs + 's）')
$afterDry = @(Test-Path -LiteralPath $fOld, $fDeep, $fNew, $fB, $fKeep)
Assert (($before -join ',') -eq ($afterDry -join ',')) ('dry 前后 Test-Path 序列一致（零删除）：' + ($afterDry -join ','))
Assert ($script:LastText -match '演练模式') 'dry：明示演练模式'
Assert (Test-Path -LiteralPath $confirmed) 'dry：写出 confirmed 指纹文件'
Assert ($script:LastText -match '回收站用量') 'dry：卷回收站状态实测行（配额闸门依据）'
$denCnt = ([regex]::Matches($script:LastText, '复核: Denied')).Count
Assert ($denCnt -eq 2) ('dry：clean 层护栏 Denied=2（实际 ' + $denCnt + '：Tier A 本体 + 具名禁区 Package Cache）')
Assert ($script:LastText -match '禁区 .{0,40}Package Cache') 'dry：Package Cache 由具名禁区拦截（新 guard 语义）'
Assert ($script:LastText -match '容器目录本体') 'dry：%APPDATA% 走 Tier A 本体拦截'
Assert ($script:LastText -match 'Keep 档位永不删除') 'dry：Keep 档拒绝并说明契约'
Assert ($script:LastText -match '不属于可执行删除') 'dry：Handoff 动作拒绝执行删除'
Assert ($script:LastText -match 'SHEmptyRecycleBinW') 'dry：EmptyRecycleBin 条目提示专用 API'

# ---- 5. 执行（-Apply；canary 决定走"真回收"还是"降级拒绝"，两分支都断言） ----
$t0 = Get-Date
Run-Clean (@('-Stage', $stage, '-Apply') + $selAll)
Write-Output '----- apply 输出（原样摘录） -----'
foreach ($ln in ($script:LastText -split "`n")) {
    if ($ln -match '条目账|文件账|名义累计|差值|回收站|已回收|Denied|Skipped|清空|告警|注意|canary') { Write-Output ('| ' + $ln) }
}
Write-Output ('| clean.ps1 apply 全程 ' + $script:LastSecs + 's')
Write-Output '---------------------------------'
Assert ($script:LastSecs -lt 120) ('未挂死：apply 全程 ' + $script:LastSecs + 's < 120s')
Assert (Test-Path -LiteralPath $dirA) 'apply：dirA 根本体保留（root 永不删）'
Assert (Test-Path -LiteralPath $fNew) 'apply：dirA\new.txt 保留（temp 年龄闸）'
Assert (Test-Path -LiteralPath $fKeep) 'apply：Keep 条目文件未动'
Assert (Test-Path -LiteralPath $env:APPDATA) 'apply：%APPDATA% 本体未动'
$probeFailed = (Test-Path -LiteralPath $fB)   # fileB 未动 = 探针判定环境降级、整批被拒（比读码/抓文本稳）
if ($probeFailed) {
    # 沙箱降级环境：按卷探针失败 → 全卷 CapBlocked → Target 记 Skipped，退出码 4（lead 决策 C）。
    Write-Output '== 环境判定：回收能力探针失败（SHFileOperationW 在本会话会静默硬删）→ 环境拒绝分支 =='
    Assert ($script:LastCode -eq 4) ('probe-fail：退出码 4（实际 ' + $script:LastCode + '）')
    Assert ($script:LastText -match 'Recycled=0\s+Skipped=4\s+Denied=3\s+HardDenied=0\s+Failed=0\s+｜\s+清空回收站=0') `
        'probe-fail：分账 Recycled=0 Skipped=4 Denied=3 HardDenied=0 Failed=0 清空=0（汇总完整输出，未被吞）'
    Assert ($script:LastText -match '无监督的永久删除') 'probe-fail：拒绝理由明示（不做无监督硬删）'
    Assert ($script:LastText -match '缺少 -ConfirmEmptyRecycleBin') 'probe-fail：Empty 条目照常走独立拒绝（不被 Target 探针吞掉）'
    Assert ($script:LastText -match '差值|\?') 'probe-fail：卷空闲实测差值行完整输出'
    Assert (Test-Path -LiteralPath $fB) 'probe-fail：fileB.txt 未被动'
    Assert (Test-Path -LiteralPath $fOld) 'probe-fail：dirA\old.bin 未被动'
    Assert (Test-Path -LiteralPath (Join-Path $dirA 'sub')) 'probe-fail：dirA\sub 未被动'
    $degraded = $true
} else {
    Assert ($script:LastText -match '缺少 -ConfirmEmptyRecycleBin') 'apply：清空回收站条目被拒（未带确认开关）'
    Assert ($script:LastText -match '差值|\?') 'apply：卷空闲实测差值行存在'
    Write-Output '== 环境判定：回收链完整 → 走真回收分支 =='
    Assert (-not (Test-Path -LiteralPath $fB)) 'apply：fileB.txt 已回收（消失）'
    Assert (-not (Test-Path -LiteralPath $fOld)) 'apply：dirA\old.bin 已回收'
    Assert (-not (Test-Path -LiteralPath (Join-Path $dirA 'sub'))) 'apply：dirA\sub 已回收（第一层子项）'
    Assert ($script:LastText -match 'Recycled=2\s+Skipped=2\s+Denied=3\s+HardDenied=0\s+Failed=0\s+｜\s+清空回收站=0') `
        'apply：分账 Recycled=2 Skipped=2 Denied=3 HardDenied=0 Failed=0 清空=0'
    Assert ($script:LastText -match '回收站元数据已证实') 'apply：Recycled 以 $I 元数据证实（非仅靠返回值）'
    Assert ($script:LastText -match '已回收进回收站的条目数=3') 'apply：RecycledFiles=3（fileB+old.bin+sub），Files 不计回收'
    # 5b. 回收站实证（只观测，不清理——测试残留文件留在回收站，报告列名由用户处理）
    $mine = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $binDir -Force -Filter '$I*' -File -ErrorAction SilentlyContinue |
        Where-Object { -not $binBaseline.ContainsKey($_.Name) })) {
        $b = Get-Content -LiteralPath $f.FullName -Encoding Byte -TotalCount 1600 -ErrorAction SilentlyContinue
        if ($null -eq $b) { continue }
        $s = [System.Text.Encoding]::Unicode.GetString($b)
        if ($s -and $s -like '*roomy-selftest*') { $mine += $f.Name }
    }
    Write-Output ('| 回收站新增且属于本测试的 $I: ' + ($mine -join ','))
    Assert ($mine.Count -ge 3) ('回收站真新增 $I >=3（实际 ' + $mine.Count + '）；残留文件请在回收站删除: fileB.txt / old.bin / sub / canary')
}

# ---- 6. 篡改拒绝：改 Bytes 后旧 confirmed 失配 ----
$rawS = Get-Content -Raw -Encoding UTF8 -LiteralPath $stage
$rawS2 = $rawS.Replace('"Bytes": 700', '"Bytes": 701')
Set-Content -LiteralPath $stage -Value $rawS2 -Encoding UTF8
Run-Clean (@('-Stage', $stage, '-Apply') + $selAll)
Assert ($script:LastCode -ne 0) '篡改：stage 被改后 -Apply 拒绝（退出码非零）'
Assert ($script:LastText -match '在演练之后被修改过') '篡改：明示哈希不一致原因'
Assert (Test-Path -LiteralPath $fNew) '篡改拒绝后：残留文件仍未被动'
Assert (Test-Path -LiteralPath $fKeep) '篡改拒绝后：Keep 文件仍未被动'

# ---- 7. 回收失败注入：0x80070005 → Failed 且绝不降级硬删除 ----
$fD = Join-Path $root 'fileD.txt'
Set-Content -LiteralPath $fD -Value ('d' * 900) -Encoding ASCII
$items4 = @()
$items4 += [pscustomobject]@{ Category='probetest'; Name='fileD'; Path=$fD; Bytes=900; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='回收失败注入样本。'; Action='Delete' }
$stage4 = Join-Path $root 'stage4.json'
@{ scanned_at=(Get-Date).ToString('o'); items=$items4 } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage4 -Encoding UTF8
Run-Clean @('-Stage', $stage4, '-Select', 'probetest')
Run-Clean @('-Stage', $stage4, '-Select', 'probetest', '-Apply', '-RecycleBinProbe', '0x80070005')
# B21 修正：原断言把"本沙箱必降级"当恒真——在正常终端里探针会真通过，测试反而变红。
# 该用例要钉的性质是"注入模式下探针仍真调 API 并如实报告结果"，通过/失败都算如实。
Assert ($script:LastText -match '探针\(观察\) C: (通过|失败)') '6a：注入模式下探针仍真调 API 并如实报告（降级环境=失败，正常环境=通过）'
Assert ($script:LastText -match '不是真实运行') '6a：注入轮带"测试观察用例、非真实运行"显式告警'
Assert ($script:LastText -match 'HardDenied=1\s+Failed=0') '6a：硬拒绝单列账目 HardDenied=1 Failed=0（不是模糊的"没删成"，也不与真失败合并）'
Assert ($script:LastText -match '被系统硬拒绝') '6a：明细措辞=系统硬拒绝（该卷回收站被禁用/沙箱不可写），批次未中止'
Assert ($script:LastCode -eq 4) ('6a：账上有 HardDenied → 退出码 4（实际 ' + $script:LastCode + '）')
Assert (Test-Path -LiteralPath $fD) '6a：文件未动——未降级、未伪装成功'

# ---- 7b. 6b：注入 SUCCESS → 模拟"真回收"账目路径（零文件系统动作 + 强制水印，lead 决策 A） ----
$fG = Join-Path $root 'fileG.txt'
Set-Content -LiteralPath $fG -Value ('g' * 600) -Encoding ASCII
$items4b = @()
$items4b += [pscustomobject]@{ Category='simtest'; Name='fileG'; Path=$fG; Bytes=600; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='SUCCESS 注入样本：验证 Recycled 账目路径。'; Action='Delete' }
$stage4b = Join-Path $root 'stage4b.json'
@{ scanned_at=(Get-Date).ToString('o'); items=$items4b } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage4b -Encoding UTF8
Run-Clean @('-Stage', $stage4b, '-Select', 'simtest')
Run-Clean @('-Stage', $stage4b, '-Select', 'simtest', '-Apply', '-RecycleBinProbe', 'SUCCESS')
Assert ($script:LastText -match 'Recycled=1\s+Skipped=0\s+Denied=0\s+HardDenied=0\s+Failed=0') '6b：SUCCESS 注入走通真回收账目路径（Recycled=1）'
Assert ($script:LastText -match '注入模拟，未验证真实回收') '6b：条目行+汇总均带 [注入模拟] 水印'
Assert ($script:LastText -match '注入模拟、无法以回收站元数据核验') '6b：模拟走 unk 记账通道（与真实"目录不可读"同一代码路径）'
Assert ($script:LastText -match 'Simulated=1') '6b：分账含 Simulated=1'
Assert ($script:LastText -match '已回收进回收站的条目数=1') '6b：RecycledFiles=1（Files 不计回收）'
Assert (Test-Path -LiteralPath $fG) '6b：文件仍在——注入只伪造判定，绝不触碰文件系统'

# ---- 7c. 6c：注入 '0x00000000'（S_OK 但文件必仍在）→ Unexpected 中止（lead 决策 B 最高危） ----
$fH = Join-Path $root 'fileH.txt'
Set-Content -LiteralPath $fH -Value ('h' * 600) -Encoding ASCII
$items4c = @()
$items4c += [pscustomobject]@{ Category='soktest'; Name='fileH'; Path=$fH; Bytes=600; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='S_OK+文件仍在 场景模拟：验证"返回值与副作用不一致"必须中止。'; Action='Delete' }
$stage4c = Join-Path $root 'stage4c.json'
@{ scanned_at=(Get-Date).ToString('o'); items=$items4c } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage4c -Encoding UTF8
Run-Clean @('-Stage', $stage4c, '-Select', 'soktest')
Run-Clean @('-Stage', $stage4c, '-Select', 'soktest', '-Apply', '-RecycleBinProbe', '0x00000000')
Assert ($script:LastText -match '返回 S_OK 但目标未消失') '6c：S_OK+文件仍在 → 告警明示"未测过的降级路径，不能判定进回收站"'
Assert ($script:LastText -match '已中止本卷剩余条目以防误删') '6c：中止本卷剩余条目（防误删），而非继续放行'
Assert ($script:LastCode -eq 4) ('6c：Unexpected → 退出码 4（实际 ' + $script:LastCode + '）')
Assert (Test-Path -LiteralPath $fH) '6c：文件未被动'

# ---- 8. 配额闸门干跑模拟（lead 指令 3：不真调 API） ----
$fE = Join-Path $root 'fileE.txt'
Set-Content -LiteralPath $fE -Value ('e' * 500) -Encoding ASCII
$items5 = @()
$items5 += [pscustomobject]@{ Category='quotatest'; Name='fileE-huge'; Path=$fE; Bytes=31457280000; Files=1; Newest=$null;
    Tier='Safe'; Default=$true; Reason='伪造 30GB 条目：超过 C 卷回收站配额，闸门应拦下且不调用回收 API。'; Action='Delete' }
$stage5 = Join-Path $root 'stage5.json'
@{ scanned_at=(Get-Date).ToString('o'); items=$items5 } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage5 -Encoding UTF8
Run-Clean @('-Stage', $stage5, '-Select', 'quotatest')
Assert ($script:LastText -match '配额预判超限') 'quota：dry 复核即报告超限 Skipped'
Run-Clean @('-Stage', $stage5, '-Select', 'quotatest', '-Apply')
if ($script:LastCode -eq 4) {
    Assert $true 'quota：apply 被卷探针拦停（此环境下等价安全拒绝）'
} else {
    Assert ($script:LastText -match 'Skipped=1\s+Denied=0\s+HardDenied=0\s+Failed=0') 'quota：apply 后账目 Skipped=1（闸门拦下，探针未触发——Target 已被配额复核清零）'
    Assert ($script:LastCode -eq 0) ('quota：无 Failed 时退出码 0（实际 ' + $script:LastCode + '）')
}
Assert (Test-Path -LiteralPath $fE) 'quota：超限条目文件原样在——从未调用回收 API'

# ---- 9. 假盘符清空观察（Z:，带 Confirm；红线不碰 C:/D:） ----
$items6 = @()
$items6 += [pscustomobject]@{ Category='zempty'; Name='emptyZ2'; Path='Z:\$Recycle.Bin'; Bytes=0; Files=0; Newest=$null;
    Tier='Safe'; Default=$true; Reason='盘符不存在观察用例。'; Action='EmptyRecycleBin' }
$stage6 = Join-Path $root 'stage6.json'
@{ scanned_at=(Get-Date).ToString('o'); items=$items6 } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage6 -Encoding UTF8
Run-Clean @('-Stage', $stage6, '-Select', 'zempty')
Run-Clean @('-Stage', $stage6, '-Select', 'zempty', '-ConfirmEmptyRecycleBin', '-Apply')
foreach ($ln in ($script:LastText -split "`n")) {
    if ($ln -match 'emptyZ2|条目账|回收能力探针') { Write-Output ('| ' + $ln) }
}
if ($script:LastCode -eq 4) {
    Assert $true 'z-empty：apply 被卷探针拦停（保守但安全，返回码观察不可达）'
} else {
    Assert ($script:LastText -match '返回 0x|无回收站') 'z-empty：不存在的盘符被如实报告返回码（无假成功，本环境实测 0x80004005）'
}
Write-Output 'NOTE: C:/D: 真回收站清空按 lead 红线未执行——Empty 成功路径未验证。'

# ---- 10. 清理（测试产物；回收站里的 5b 条目按 lead 指令保留） ----
Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
Assert (-not (Test-Path -LiteralPath $root)) '本轮自测临时区已清理'
foreach ($stale in @((Join-Path $env:TEMP 'roomy-selftest-46005409'), (Join-Path $env:TEMP 'roomy-selftest-7d7c4f40'))) {
    if (Test-Path -LiteralPath $stale) { Remove-Item -LiteralPath $stale -Recurse -Force -ErrorAction SilentlyContinue }
    Assert (-not (Test-Path -LiteralPath $stale)) ('历史残留已删除: ' + $stale)
}

Write-Output ''
$script:SwAll.Stop()
Write-Output (('[TIME] 测试总耗时 = {0}s（单步耗时见各 [TIME] Run-Clean 行）' -f [Math]::Round($script:SwAll.Elapsed.TotalSeconds, 1)))
Write-Output (('==== 断言汇总: PASS={0} FAIL={1} ====' -f $script:Pass, $script:Fail))
foreach ($fl in $script:FailList) { Write-Output ('  FAIL: ' + $fl) }
if ($script:Fail -gt 0) { exit 1 }
exit 0








