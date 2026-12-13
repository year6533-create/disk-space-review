<#
_test_props.ps1 — disk-space-review 属性测试套件（2026-12-13 审计落地）。

与样本断言的区别：每条都对**随机输入空间**验证一个不变量，预言机独立于被测代码；
固定 -Seed 可复现；失败时打印肇事输入。编号 B01..B21 与 I 组，对应报告
《dsr_analysis_report.md》的"已修 bug → 属性测试"目录与不变量清单。

  运行：powershell -NoProfile -ExecutionPolicy Bypass -File _test_props.ps1 [-Seed 20261213] [-Quick] [-Only B01,B12]

  分级：静态断言与廉价判定测试任何环境可跑；
        子进程行为测试（B03/B10/B11/B18c/B19）要起 powershell.exe，用 -Quick 跳过。
  红线：全程只动 $env:TEMP 下本脚本自建的目录；绝不触碰用户文件与真回收站内容。
#>
param(
    [int] $Seed = 20261213,
    [switch] $Quick,
    [string] $Only = ''
)
$ErrorActionPreference = 'Stop'
$script:R = New-Object System.Random $Seed
$script:Pass = 0; $script:Fail = 0
$scriptsDir = $PSScriptRoot
function Assert([bool]$cond, [string]$what, [string]$detail = '') {
    if ($cond) { Write-Output ('PASS  ' + $what); $script:Pass += 1 }
    else { Write-Output ('FAIL  ' + $what + $(if ($detail) { '  <<' + $detail + '>>' } else { '' })); $script:Fail += 1 }
}
function RandName([int]$n) { -join (1..$n | ForEach-Object { [char](97 + $R.Next(0, 26)) }) }
function Read-Text($f) { [IO.File]::ReadAllText($f, (New-Object System.Text.UTF8Encoding $true)) }
function Strip-Comments($t) {
    $t = [regex]::Replace($t, '(?s)<#.*?#>', ' ')          # 块注释
    $lines = $t -split "`r?`n" | ForEach-Object {
        if ($_.TrimStart().StartsWith('#')) { '' } else { $_ }
    }
    return ($lines -join "`n")
}
$src = @{
    guard  = Read-Text (Join-Path $scriptsDir 'guard.ps1')
    scan   = Read-Text (Join-Path $scriptsDir 'scan.ps1')
    clean  = Read-Text (Join-Path $scriptsDir 'clean.ps1')
    dupes  = Read-Text (Join-Path $scriptsDir 'dupes.ps1')
    apps   = Read-Text (Join-Path $scriptsDir 'apps.ps1')
    tdupe  = Read-Text (Join-Path $scriptsDir '_test_dupes.ps1')
    tclean = Read-Text (Join-Path $scriptsDir '_test_clean.ps1')
}
. (Join-Path $scriptsDir 'guard.ps1')
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$work = Join-Path $env:TEMP ('dsr-props-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $work | Out-Null

# 子进程运行器：cmd /c 文件重定向（Stop 下 2>&1 会把原生 stderr 升为异常；Start-Process
# 重定向在 DSH 沙箱被拒——两条实测坑都绕开，模式抄自 _test_clean 头部注释）。
function Run-Sub($psFile, $argv) {
    $outF = Join-Path $work 'sub.out'; $errF = Join-Path $work 'sub.err'
    $argStr = '-NoProfile -ExecutionPolicy Bypass -File "' + $psFile + '"'
    foreach ($a in $argv) { $argStr += ' "' + ([string]$a) + '"' }
    $null = @(cmd /c ('powershell.exe ' + $argStr + ' > "' + $outF + '" 2> "' + $errF + '"'))
    $code = $LASTEXITCODE
    $txt = ((@(Get-Content -LiteralPath $outF -Encoding UTF8 -ErrorAction SilentlyContinue) +
             @(Get-Content -LiteralPath $errF -Encoding UTF8 -ErrorAction SilentlyContinue)) -join "`n")
    return @{ Code = $code; Text = $txt }
}

$sections = [ordered]@{}
function Section($id, $script) { $sections[$id] = $script }

# ---------------- B01 SHFILEOPSTRUCTW 字段顺序与 ABI 偏移 ----------------
Section 'B01' {
    # 属性：从 clean.ps1 **原文**提取结构体源码并真编译，逐字段偏移必须等于 Win32
    # SHFILEOPSTRUCTW 规范布局。曾把 fFlags 放 pFrom 之前——返回正常但错位（挂死 120s 真因）。
    $m = [regex]::Matches($src.clean, "(?s)Add-Type -TypeDefinition @'\r?\n(.*?)\r?\n'@")
    $code = $null
    foreach ($b in $m) { if ($b.Groups[1].Value -match 'ROOMYSHFILEOPSTRUCTW') { $code = $b.Groups[1].Value } }
    Assert ($null -ne $code) 'B01 从 clean.ps1 原文提取到结构体定义'
    if (-not $code) { return }
    if ('FullLanguage' -ne [string]$ExecutionContext.SessionState.LanguageMode) {
        Assert $false 'B01 语言模式非 FullLanguage，无法编译校验'
        return
    }
    Add-Type -TypeDefinition $code
    $t = [ROOMYSHFILEOPSTRUCTW]
    $parsed = @([regex]::Matches($code, 'public\s+(\w+)\s+(\w+);') | ForEach-Object { ,@($_.Groups[1].Value, $_.Groups[2].Value) })
    $canon = @(,@('IntPtr','hwnd')) + @(,@('uint','wFunc')) + @(,@('string','pFrom')) + @(,@('string','pTo')) +
             @(,@('uint','fFlags')) + @(,@('int','fAnyOperationsAborted')) + @(,@('IntPtr','hNameMappings')) + @(,@('string','lpName'))
    $orderOk = ($parsed.Count -eq $canon.Count)
    for ($i = 0; $i -lt [Math]::Min($parsed.Count, $canon.Count); $i++) {
        if ($parsed[$i][0] -ne $canon[$i][0]) { $orderOk = $false }
    }
    Assert $orderOk 'B01 源码字段(类型)顺序 == 规范 SHFILEOPSTRUCTW 顺序' (($parsed | ForEach-Object { $_[1] }) -join ',')
    $exp64 = @(0, 8, 16, 24, 32, 36, 40, 48); $exp32 = @(0, 4, 8, 12, 16, 20, 24, 28)
    $exp = $exp64; $sz = 56
    if ([IntPtr]::Size -ne 8) { $exp = $exp32; $sz = 32 }
    $names = @('hwnd', 'wFunc', 'pFrom', 'pTo', 'fFlags', 'fAnyOperationsAborted', 'hNameMappings', 'lpName')
    $offOk = $true; $bad = ''
    for ($i = 0; $i -lt 8; $i++) {
        $o = [Runtime.InteropServices.Marshal]::OffsetOf($t, $names[$i])
        if ($o -ne $exp[$i]) { $offOk = $false; $bad += ('{0}={1}≠{2} ' -f $names[$i], $o, $exp[$i]) }
    }
    # SizeOf($t) 在 PS5.1 会绑到 object 重载报"cannot be marshaled"；5.1 又不支持
    # ::SizeOf[Type]() 泛型语法——用实例重载。
    $inst = [Activator]::CreateInstance($t)
    $real = [Runtime.InteropServices.Marshal]::SizeOf($inst)
    Assert ($offOk -and ($real -eq $sz)) 'B01 编译后逐字段偏移与 SizeOf 等于规范值' ($bad + ' size=' + $real)
}

# ---------------- B02 pFrom/pTo 双 null 终止 ----------------
Section 'B02' {
    Assert ($src.clean -match '(?m)^\s*\$op\.pFrom = \$Path \+ "`0"') 'B02 pFrom 构造 = 路径 + 一个反引号0（封送自动补第二个）'
    Assert ($src.clean -match '(?m)^\s*\$op\.pTo = "`0"') 'B02 pTo 构造 = 单反引号0（不得给空串——只有单个终止符）'
    $bad = 0
    for ($i = 0; $i -lt 30; $i++) {
        $seg = RandName (3 + $R.Next(0, 12))
        $p = Join-Path $work ($seg + $(if ($R.Next(0, 2)) { " '$seg'" } else { ' 中文' + $seg }))
        $s = $p + "`0"
        if ([int][char]$s[$s.Length - 1] -ne 0) { $bad++ }
        if ($s.IndexOf("`0") -ne $s.Length - 1) { $bad++ }        # 路径本体必须不含 NUL，仅尾随一个
    }
    Assert ($bad -eq 0) 'B02 随机 30 路径（空格/引号/中文）构造后恰好一个嵌入 NUL 且在尾部' ("bad=$bad")
}

# ---------------- B03 注入码 × 账目闭合、文件零触碰 ----------------
Section 'B03' {
    if ($Quick) { return }
    $dir = Join-Path $work 'b03'; New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $files = @(); $sum = 0
    for ($i = 0; $i -lt 2 + $R.Next(0, 2); $i++) {
        $f = Join-Path $dir ('f' + $i + '.bin')
        Set-Content -LiteralPath $f -Value (('x' * (120 + $R.Next(0, 180)))) -Encoding ASCII -NoNewline
        $files += $f; $sum += (Get-Item -LiteralPath $f).Length
    }
    $items = @([pscustomobject]@{ Category = 'b03test'; Name = 'dir'; Path = $dir; Bytes = $sum; Files = 2;
        Newest = $null; Tier = 'Safe'; Default = $true; Reason = 'props B03'; Action = 'Delete' })
    $stage = Join-Path $work 'b03.json'
    @{ scanned_at = (Get-Date).ToString('o'); items = $items } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage -Encoding UTF8
    # 预言机必须照规格分类：0x80070005 与 0x80004005 都是**已知硬拒绝码**（clean 契约），
    # 只有二者之外的码才走"意外返回码→整批中止"。首版把 0x80004005 当意外码——测试自身违约。
    $randCode = @('0x80070020', '0xC00000BB', '0x80070002')[$R.Next(0, 3)]
    $cases = @(
        @{ c = 'SUCCESS';    want = 'Recycled=1\s+Skipped=0\s+Denied=0\s+HardDenied=0\s+Failed=0'; wm = '注入模拟' },
        @{ c = '0x00000000'; want = ''; wm = '返回 S_OK 但目标未消失' },
        @{ c = '0x80070005'; want = 'HardDenied=1\s+Failed=0'; wm = '被系统硬拒绝' },
        @{ c = '0x80004005'; want = 'HardDenied=1\s+Failed=0'; wm = '被系统硬拒绝' },
        @{ c = $randCode;    want = ''; wm = '意外返回码' }
    )
    foreach ($cs in $cases) {
        $null = Run-Sub (Join-Path $scriptsDir 'clean.ps1') @('-Stage', $stage, '-Select', 'b03test')
        $r = Run-Sub (Join-Path $scriptsDir 'clean.ps1') @('-Stage', $stage, '-Select', 'b03test', '-Apply', '-RecycleBinProbe', $cs.c)
        $bucketSum = @([regex]::Matches($r.Text, '(?m)条目账：Recycled=(\d+)\s+Skipped=(\d+)\s+Denied=(\d+)\s+HardDenied=(\d+)\s+Failed=(\d+)') |
            ForEach-Object { [int]$_.Groups[1].Value + [int]$_.Groups[2].Value + [int]$_.Groups[3].Value + [int]$_.Groups[4].Value + [int]$_.Groups[5].Value })
        Assert ($bucketSum.Count -eq 1 -and $bucketSum[0] -eq 1) ('B03[' + $cs.c + '] 五桶和==条目数(1)，账目闭合') ("sums=" + ($bucketSum -join ','))
        Assert ($r.Text -match [regex]::Escape($cs.wm)) ('B03[' + $cs.c + '] 期望语义出现：' + $cs.wm)
        if ($cs.want) {
            Assert ($r.Text -match $cs.want) ('B03[' + $cs.c + '] 分账形如 ' + $cs.want)
        }
        $untouched = $true; foreach ($f in $files) { if (-not (Test-Path -LiteralPath $f)) { $untouched = $false } }
        Assert $untouched ('B03[' + $cs.c + '] 注入全程零文件系统动作（所有夹具文件仍在）')
    }
    $rf = Run-Sub (Join-Path $scriptsDir 'clean.ps1') @('-Stage', $stage, '-Select', 'b03test', '-Apply', '-RecycleBinProbe', '0x80004005')
    Assert ($rf.Code -eq 4) 'B03 HardDenied ⇒ 退出码 4（环境不支持回收站）' ("code=" + $rf.Code)
}

# ---------------- B04 不得再引用 SHQueryRecycleBinW ----------------
Section 'B04' {
    $code = Strip-Comments $src.clean
    Assert ($code -notmatch 'SHQueryRecycleBin') 'B04 clean.ps1 代码（注释外）不再引用本机不可用的 SHQueryRecycleBinW（防"顺手加回来"）'
}

# ---------------- B05 @($set) 集合返回不退化 ----------------
Section 'B05' {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($w in @('alpha', 'beta', 'gamma')) { [void]$set.Add($w) }
    $good = @($set); $n = 0; foreach ($x in $good) { $n++ }
    $badv = ,$set; $n2 = 0; foreach ($x in $badv) { $n2++ }
    Assert ($n -eq 3 -and $n2 -eq 1) 'B05 @($set) 逐元素枚举 / `,$set` 退化为 1——陷阱真实存在' ("n=$n n2=$n2")
    Assert ($src.scan -match 'return @\(\$set\)') 'B05 scan.ps1 Get-InstalledNameSet 用 @($set) 返回'
}

# ---------------- B06 原生命令必须先收全量再取首行 ----------------
Section 'B06' {
    $all = @(cmd /c "echo first & echo second 2>nul")
    Assert ($all.Count -ge 2 -and $all[0] -match 'first') 'B06 多行原生命令全量收集后取首行，Stop 下不抛 PipelineStopped' ($all -join '/')
    $hits = [regex]::Matches((Strip-Comments $src.scan), "cmd /c[^\r\n]*\|\s*Select-Object\s+-First")
    Assert ($hits.Count -eq 0) 'B06 scan.ps1 不存在 `cmd /c ... | Select-Object -First`（漏报 691MB 缓存的原罪）'
}

# ---------------- B07 用户 temp 不依赖 $env:TEMP ----------------
Section 'B07' {
    # 只对**代码**断言（注释里允许提及这个坑）；`\$L` 是正则转义——PS 里 ` 转义不改变正则的 $ 锚点语义。
    Assert ((Strip-Comments $src.scan) -notmatch '\$env:TEMP') 'B07 scan.ps1 代码不引用 $env:TEMP（沙箱会把它重写为私有空气目录）'
    # 单引号串：`\$` 才是正则转义；双引号串里 PS 会先插值 `$L` 本身（StrictMode 下直接炸）。
    Assert ($src.scan -match 'Add-Item ''temp'' ''User temp'' \(Join-Path \$L ''Temp''\)') 'B07 用户 temp 显式取 %LOCALAPPDATA%\Temp 本体'
}

# ---------------- B08 += 账本通道不回退 ----------------
Section 'B08' {
    $rows = @(); $n = 10 + $R.Next(0, 20)
    for ($i = 0; $i -lt $n; $i++) { $rows += [pscustomobject]@{ S = $i } }
    Assert (@($rows).Count -eq $n) ('B08 数组 += 追加 ' + $n + ' 条后计数正确')
    Assert ($src.clean -match 'function Add-Row \{[\s\S]{0,200}?\$script:Rows \+=') 'B08 clean.ps1 Add-Row 走 += 内联通道（List+@() 曾抛 ArgumentException）'
}

# ---------------- B09 函数名不得撞内置别名 ----------------
Section 'B09' {
    $alias = @{}; foreach ($a in (Get-Alias)) { $alias[$a.Name.ToLowerInvariant()] = $true }
    $coll = @()
    foreach ($k in 'guard', 'scan', 'clean', 'dupes', 'apps') {
        foreach ($m in [regex]::Matches($src[$k], '(?mi)^\s*function\s+([A-Za-z][\w\-]*)')) {
            $nm = $m.Groups[1].Value
            if ($alias.ContainsKey($nm.ToLowerInvariant())) { $coll += ($k + ':' + $nm) }
        }
    }
    Assert ($coll.Count -eq 0) 'B09 全部脚本函数名与内置别名零碰撞（`function gp` 会被别名劫持——实测踩过）' ($coll -join ',')
}

# ---------------- B10 -Path 逗号拆根 ----------------
Section 'B10' {
    if ($Quick) { return }
    $r1 = Join-Path $work 'b10a'; $r2 = Join-Path $work 'b10b'; $r3 = Join-Path $work ('weird,name')
    foreach ($d in @($r1, $r2, $r3)) { New-Item -ItemType Directory -Force -Path $d | Out-Null }
    $blob = New-Object byte[] 4096; $R.NextBytes($blob)
    [IO.File]::WriteAllBytes((Join-Path $r1 'a.bin'), $blob)
    [IO.File]::WriteAllBytes((Join-Path $r2 'b.bin'), $blob)
    $j = Join-Path $work 'b10.json'
    $null = Run-Sub (Join-Path $scriptsDir 'dupes.ps1') @('-Path', ($r1 + ',' + $r2), '-MinSize', '1', '-Out', $j)
    $st = $null; if (Test-Path -LiteralPath $j) { $st = Get-Content -LiteralPath $j -Raw | ConvertFrom-Json }
    Assert ($st -and @($st.roots).Count -eq 2) 'B10 两个真实根逗号连写 → 拆为 2 根' ($(if ($st) { @($st.roots).Count } else { 'no json' }))
    $j2 = Join-Path $work 'b10c.json'
    $null = Run-Sub (Join-Path $scriptsDir 'dupes.ps1') @('-Path', ($r3 + ',' + (Join-Path $work 'nope-zz')), '-MinSize', '1', '-Out', $j2)
    $st2 = $null; if (Test-Path -LiteralPath $j2) { $st2 = Get-Content -LiteralPath $j2 -Raw | ConvertFrom-Json }
    Assert ($st2 -and @($st2.roots).Count -eq 1) 'B10 任一段不存在 → 不拆，整串当单根处理（含逗号目录名不误伤）' ($(if ($st2) { @($st2.roots).Count } else { 'no json' }))
}

# ---------------- B11 -Out 防呆有可读原因 ----------------
Section 'B11' {
    if ($Quick) { return }
    $od = Join-Path $work 'outdir'; New-Item -ItemType Directory -Force -Path $od | Out-Null
    $o = Run-Sub (Join-Path $scriptsDir 'dupes.ps1') @('-Path', $work, '-MinSize', '1024', '-Out', $od)
    Assert ($o.Code -ne 0 -and $o.Text -match '拒绝写入') 'B11 -Out 指目录 → 结构化拒绝而非 UnauthorizedAccessException'
    Assert (-not (Test-Path -LiteralPath (Join-Path $od 'b10.json'))) 'B11 目录内未被写入任何文件'
    $o2 = Run-Sub (Join-Path $scriptsDir 'dupes.ps1') @('-Path', $work, '-MinSize', '1024', '-Out', (Join-Path $work 'no\such\parent\x.json'))
    Assert ($o2.Code -ne 0 -and $o2.Text -match '父目录') 'B11 -Out 缺父目录 → 指名父目录不存在'
}

# ---------------- B12 .net 链上任一层必拦（fuzz） ----------------
Section 'B12' {
    $bad = 0; $fp = 0
    for ($i = 0; $i -lt 40; $i++) {
        $depth = 2 + $R.Next(0, 5)
        $pos = 1 + $R.Next(0, $depth)
        $dotNetForm = @('.net', '.NET', '.NeT')[$R.Next(0, 3)]
        $segs = @(); for ($d = 1; $d -le $depth; $d++) { $segs += $(if ($d -eq $pos) { $dotNetForm } else { RandName (4 + $R.Next(0, 6)) }) }
        $p = $work; foreach ($s in $segs) { $p = Join-Path $p $s }
        $blocked = $false
        try { $null = Test-PathGuard -Path $p } catch { $blocked = ($_.Exception.Message -like '拒绝操作*') }
        if (-not $blocked) { $bad++; Write-Output ('   肇事: ' + $p) }
    }
    Assert ($bad -eq 0) 'B12 随机深度/位置/大小写的 .net 链（40 例）全部拦截（末级名检查曾放行中间层）'
    for ($i = 0; $i -lt 20; $i++) {
        $p = Join-Path $work ((RandName 6) + 'net' + (RandName 4) + '.bin')   # 含 net 字样但不是 .net 层——应放行
        $threw = $false; $msg = ''
        try { $null = Test-PathGuard -Path $p } catch { $threw = $true; $msg = $_.Exception.Message }
        if ($threw) { $fp++; Write-Output ('   误杀: ' + $p + ' -> ' + $msg) }
    }
    Assert ($fp -eq 0) 'B12 无 .net 层的合法绝对路径 20 例零误杀'
}

# ---------------- B13 InstallLocation 包裹引号 ----------------
Section 'B13' {
    . (Join-Path $scriptsDir 'apps.ps1')          # dot-source → $MyInvocation.InvocationName=='.' → 只导出函数
    $bad = 0
    for ($i = 0; $i -lt 20; $i++) {
        $core = RandName 8
        foreach ($wrap in @('"{0}"', "'{0}'", '{0}', ' "{0} " ')) {
            $s = [string]::Format($wrap, $core)
            $a = Remove-WrapperQuote $s; $b = Remove-WrapperQuote $a
            if ($a.Trim() -ne $core -or $b -ne $a) { $bad++ }
        }
    }
    Assert ($bad -eq 0) 'B13 Remove-WrapperQuote 随机 80 例：剥净 + 幂等'
    $tdir = Join-Path $work 'b13'; New-Item -ItemType Directory -Force -Path $tdir | Out-Null
    Set-Content -LiteralPath (Join-Path $tdir 'x.bin') -Value 'abc' -Encoding ASCII
    $t1 = Resolve-InstallTarget -Location $tdir
    $t2 = Resolve-InstallTarget -Location ('"' + $tdir + '"')
    Assert ($t1.Status -eq 'measured' -and $t2.Status -eq 'measured' -and $t1.Bytes -eq $t2.Bytes) 'B13 带/不带包裹引号 → 同一实测结果（曾整块丢失 InstallLocation）'
    $t3 = Resolve-InstallTarget -Location $env:LOCALAPPDATA
    Assert ($t3.Status -eq 'container-root') 'B13 容器根（%LOCALAPPDATA% 本体）不整树测量'
}

# ---------------- B14/B15/B16/B20/B21 静态防回潮 ----------------
Section 'B14to21' {
    Assert ($src.apps -notmatch '应约 226') 'B14 apps.ps1 无硬编码"本机应约 226"类对照常量（换机即假对照）'
    Assert ($src.tdupe -match '\$Host\.UI\.WriteLine\(') 'B15 测试标题走 Host.UI（Write-Output 会污染返回值数组使 -match 只求值一次）'
    Assert ($src.tdupe -notmatch 'deepseek-harness') 'B20 禁区演示目录不再深埋在 Documents 三层壳下（跑完留空壳污染）'
    Assert ($src.tdupe -match "GetFolderPath\('MyDocuments'\)") 'B20 禁区演示目录直接建在 MyDocuments 根'
    Assert ($src.tclean -match '探针\\\(观察\\\) C: \(通过\|失败\)') 'B21 6a 断言不再把"沙箱必降级"当恒真（正常终端里探针会真通过）'
    $cv = Strip-Comments $src.clean
    Assert ($cv -match '-Filter ''\$R\*''') 'B16 回收站用量枚举用 $R* 前缀（覆盖文件与目录两类条目）'
    Assert ([regex]::IsMatch($cv, 'DirectoryInfo[\s\S]{0,220}-Recurse -File')) 'B16 目录类 $R 条目递归求和（$I.i64Size 恒 0 不可用——上游低估用量的原罪）'
}

# ---------------- B18 护栏是输入的纯函数（绝对性 + 跨 CWD 一致） ----------------
Section 'B18' {
    $forms = @('C:', 'D:', 'Temp', '..\..\pip', '.\x', 'C:', 'x.txt')
    $bad = 0
    foreach ($f in $forms) {
        $threw = $false; $msg = ''
        try { $null = Test-PathGuard -Path $f } catch { $threw = $true; $msg = $_.Exception.Message }
        if (-not ($threw -and $msg -like '拒绝操作*')) { $bad++; Write-Output ('   放行或文案异常: ' + $f + ' -> ' + $msg) }
    }
    Assert ($bad -eq 0) 'B18 相对形态一律拒绝且文案合规（曾随进程 CWD 放行裸盘符）'
    Assert ((Test-PathGuard -Path (Join-Path $work 'ok.bin')) -eq $true) 'B18 合法绝对路径照常放行（不误伤）'
    if (-not $Quick) {
        $probe = Join-Path $work 'cwdprobe.ps1'
        @'
param([string]$C = '')
if ($C) { Set-Location -LiteralPath $C }
. $env:DSR_SCRIPTS\guard.ps1
try { $null = Test-PathGuard -Path 'C:'; Write-Output 'LEAK' } catch { Write-Output 'BLOCKED' }
'@ | Set-Content -LiteralPath $probe -Encoding UTF8
        $env:DSR_SCRIPTS = ($scriptsDir + '\')
        $oA = Run-Sub $probe @('-C', $work)
        $oB = Run-Sub $probe @('-C', (Join-Path $env:SystemRoot 'System32'))
        Assert ($oA.Text -match 'BLOCKED' -and $oB.Text -match 'BLOCKED') 'B18 两个不同进程 CWD 下 "C:" 判定一致（纯函数性）' ($oA.Text.Trim() + ' / ' + $oB.Text.Trim())
    }
}

# ---------------- B19 temp 年龄闸递归到目录级 ----------------
Section 'B19' {
    if ($Quick) { return }
    $base = Join-Path $work 'b19temp'; New-Item -ItemType Directory -Force -Path $base | Out-Null
    $old = (Get-Date).AddDays(-5)
    $fo = Join-Path $base 'oldfile.bin'; 'o' * 200 | Set-Content -LiteralPath $fo -Encoding ASCII -NoNewline
    (Get-Item $fo).LastWriteTime = $old
    $youngDir = Join-Path $base 'youngdir'; $deep = Join-Path $youngDir 'deep.bin'
    New-Item -ItemType Directory -Force -Path $youngDir | Out-Null
    'y' * 100 | Set-Content -LiteralPath $deep -Encoding ASCII -NoNewline
    (Get-Item $deep).LastWriteTime = (Get-Date)
    # 父目录 mtime 也改旧：证明年龄闸必须**递归到子树**，而非只看目录自身时间戳（反例⑥）
    (Get-Item $youngDir).LastWriteTime = $old
    $oldDir = Join-Path $base 'olddir'; New-Item -ItemType Directory -Force -Path $oldDir | Out-Null
    $of2 = Join-Path $oldDir 'a.bin'; 'a' * 50 | Set-Content -LiteralPath $of2 -Encoding ASCII -NoNewline
    (Get-Item $of2).LastWriteTime = $old; (Get-Item $oldDir).LastWriteTime = $old
    $items = @([pscustomobject]@{ Category = 'temp'; Name = 'b19'; Path = $base; Bytes = 350; Files = 3;
        Newest = $null; Tier = 'Safe'; Default = $true; Reason = 'props B19'; Action = 'Delete' })
    $stage = Join-Path $work 'b19.json'
    @{ scanned_at = (Get-Date).ToString('o'); items = $items } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $stage -Encoding UTF8
    $null = Run-Sub (Join-Path $scriptsDir 'clean.ps1') @('-Stage', $stage, '-Select', 'b19')
    $r = Run-Sub (Join-Path $scriptsDir 'clean.ps1') @('-Stage', $stage, '-Select', 'b19', '-Apply', '-RecycleBinProbe', 'SUCCESS')
    Assert ($r.Text -match '一日内保留=0 文件 \+ 1 目录') 'B19 旧父目录里的新文件不再随目录整体回收：YoungDirs=1（反例⑥）' (($r.Text -split "`n" | Where-Object { $_ -match '一日内保留' }) -join ' | ')
    Assert (Test-Path -LiteralPath $deep) 'B19 新文件原样在场（注入通道零 FS 动作）'
    Assert ($r.Text -match 'Recycled=1') 'B19 其余合规目标正常走账（年龄闸不误杀全目录）'
}

# ---------------- I 组：只读契约 + 文案前缀 + Tier 值域 ----------------
Section 'I' {
    foreach ($k in 'scan', 'dupes', 'apps') {
        $body = Strip-Comments $src[$k]
        $hits = [regex]::Matches($body, 'Remove-Item|SHFileOperation|SHEmptyRecycleBin|Start-Process|Set-ItemProperty|New-ItemProperty')
        Assert ($hits.Count -eq 0) ('I2 ' + $k + '.ps1 零删除/零执行原语（只读契约）') (($hits | ForEach-Object { $_.Value } | Select-Object -First 2) -join ',')
    }
    $cb = Strip-Comments $src.clean
    $ri = [regex]::Matches($cb, 'Remove-Item')
    Assert ($ri.Count -eq 2) 'I2 clean.ps1 仅两处 Remove-Item（均为本脚本自造的临时文件）' ('count=' + $ri.Count)
    $rc = ([regex]::Matches($cb, 'Invoke-RecyclePath\s')).Count
    Assert ($rc -le 4) 'I4 回收原语调用点受控（定义+探针+主循环）' ('sites=' + $rc)
    $tiers = @()
    foreach ($mm in [regex]::Matches($src.scan, "Tier\s*=\s*'(\w+)'")) { $tiers += $mm.Groups[1].Value }
    foreach ($mm in [regex]::Matches($src.scan, "Add-Item\s+\S+\s+\S+\s+\S+\s+'(\w+)'")) { $tiers += $mm.Groups[1].Value }
    $uniq = @($tiers | Sort-Object -Unique)
    $ok = ($uniq.Count -gt 0)
    foreach ($x in $uniq) { if ($x -notin @('Safe', 'Check', 'Keep')) { $ok = $false } }
    Assert $ok 'I-档 scan.ps1 实际产出的 Tier ⊆ {Safe,Check,Keep}，无幽灵档 Rebuilds' ($uniq -join ',')
    $badMsg = 0
    for ($i = 0; $i -lt 15; $i++) {
        $cand = @('C:\', $env:SystemRoot, (Join-Path $work 'x.txt'), '\\s\h', 'C:\Windows', (Join-Path $env:USERPROFILE 'Documents'))[$R.Next(0, 6)]
        try { $null = Test-PathGuard -Path $cand }
        catch { if ($_.Exception.Message -notlike '拒绝操作*') { $badMsg++; Write-Output ('   文案违规: ' + $cand + ' -> ' + $_.Exception.Message) } }
    }
    Assert ($badMsg -eq 0) 'D4/I 一切命中护栏的异常文案以「拒绝操作：」开头（上层据此区分拒绝与失败）'
    # I-变体：禁区的 8.3 短名/尾点/尾空格/双斜杠/正斜杠形态必须同样被拦（折叠依赖原生
    # GetFullPathName，见 guards.md §1.5 末注——这是隐式依赖，必须钉住）；同前缀非禁区不得误杀。
    $upDir = Split-Path $env:USERPROFILE -Parent      # C:\Users
    $docShort = Join-Path $env:USERPROFILE 'DOCUME~1'
    $variants = @('C:\Windows.', 'C:\Windows ', 'C:\\Windows\\Temp', 'C:/Windows/Temp', 'C:\PROGRA~1', 'C:\PROGRA~3', $docShort + '\x.docx')
    $vBad = 0
    foreach ($v in $variants) {
        $threw = $false
        try { $null = Test-PathGuard -Path $v } catch { $threw = $true }
        if (-not $threw) { $vBad++; Write-Output ('   变体放行: ' + $v) }
    }
    Assert ($vBad -eq 0) 'I-变体 禁区词法变体（短名/尾点/尾空格/双斜杠/正斜杠）全部拦截'
    $fpBad = 0
    foreach ($v in @((Join-Path (Split-Path $env:SystemRoot -Parent) 'WindowsOld'), (Join-Path $env:SystemRoot ..\WindowsOld2))) {
        $threw = $false; $msg = ''
        try { $null = Test-PathGuard -Path $v } catch { $threw = $true; $msg = $_.Exception.Message }
        # WindowsOld 类同前缀目录：只允许被"其它正当规则"拦（如位于某父禁区下），不得因 StartsWith 误杀
        if ($threw -and $msg -match '位于禁区') { $fpBad++; Write-Output ('   前缀误杀: ' + $v) }
    }
    Assert ($fpBad -eq 0) 'I-变体 同前缀非禁区目录不被 StartsWith 式误杀（链级等值语义）'
}

# ---------------- 汇总 ----------------
$sel = @(); if ($Only) { $sel = @($Only.Split(',') | ForEach-Object { $_.Trim().ToUpperInvariant() }) }
foreach ($id in $sections.Keys) {
    if ($sel.Count -gt 0 -and $sel -notcontains $id) { continue }
    Write-Output ('--- ' + $id + ' ---')
    try { & $sections[$id] } catch {
        Assert $false ($id + ' 段自身异常（视为套件失败，必须修）') $_.Exception.Message
    }
}
if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
Write-Output ('==== 属性测试汇总 Seed=' + $Seed + ' PASS=' + $script:Pass + ' FAIL=' + $script:Fail + ' ====')
if ($script:Fail -gt 0) { exit 1 } else { exit 0 }
