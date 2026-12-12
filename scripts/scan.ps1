<#
scan.ps1 — 只读扫描。全程无任何删除调用（对齐上游 Scanner 的契约："Nothing here deletes."）

用法：
  powershell -NoProfile -ExecutionPolicy Bypass -File scan.ps1 -Out stage.json
  ... -IncludeSpaceMap -Top 25
  ... -Compare snapshot_before.json     # 对比上次快照，说明数字是相对哪一次算的

输出 stage.json 供 clean.ps1 使用。控制台只打印分组摘要。
#>
[CmdletBinding()]
param(
    [string] $Out = '',
    [string] $Compare = '',
    [switch] $IncludeSpaceMap,
    [int]    $Top = 25
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guard.ps1')

$L  = $env:LOCALAPPDATA
$R  = $env:APPDATA
$PD = $env:ProgramData
$W  = $env:SystemRoot
$UP = $env:USERPROFILE
$Elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

# ---------- Chromium 布局识别（不靠目录名，CacheFinder.cs:19-29） ----------
function Find-ChromiumCache {
    param([string]$Root, [int]$Depth = 0)
    if ($Depth -gt 6) { return }                              # 上游唯一一处深度限制
    if (-not (Test-Path -LiteralPath $Root)) { return }
    $dir = Get-Item -LiteralPath $Root -Force -ErrorAction SilentlyContinue
    if ($null -eq $dir) { return }
    if (($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return }
    if ($dir.Name -eq '.net') { return }

    $subs = @()
    try { $subs = @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue) } catch { return }
    $names = $subs | ForEach-Object { $_.Name }
    foreach ($s in $subs) {
        if ($s.Name -in @('Cache', 'Code Cache', 'GPUCache')) {
            # 必须像浏览器缓存：父目录里另有 Code Cache / GPUCache，或 Cache 内有 Cache_Data
            $sibling = ($names | Where-Object { $_ -in @('Code Cache','GPUCache') -and $_ -ne $s.Name }).Count
            $hasData = Test-Path -LiteralPath (Join-Path $s.FullName 'Cache_Data')
            if ($sibling -gt 0 -or $hasData) { Write-Output $s.FullName }
        }
    }
    foreach ($s in $subs) { Find-ChromiumCache -Root $s.FullName -Depth ($Depth + 1) }
}

# ---------- 卸载残留（LeftoverFinder 六道闸门） ----------
$Never = @(
 'Microsoft','Windows','Packages','Temp','Programs','Publishers','Comms','ConnectedDevicesPlatform',
 'D3DSCache','CrashDumps','IsolatedStorage','VirtualStore','PlaceholderTileLogoFolder','Package Cache',
 'Microsoft Help','Microsoft_Corporation','MicrosoftEdge','History','NVIDIA','NVIDIA Corporation','AMD',
 'ATI','Intel','Realtek','npm','npm-cache','pip','Yarn','NuGet','pnpm','pnpm-cache','node-gyp','Python',
 'Java','Sun','Oracle','Adobe','Google','Mozilla','BraveSoftware','Opera Software','Vivaldi','Chromium',
 'Steam','Discord','Spotify','Slack','Code','Battle.net','EpicGamesLauncher','Electronic Arts',
 'Ubisoft Game Launcher','Riot Games','GOG.com','Roomy','SquirrelTemp','Downloaded Installations',
 'ElevatedDiagnostics','Android','apkstart','DeepSeek Harness','dotnet','Git','nodejs')

function Get-Normalized([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return '' }
    -join ($s.ToLower().ToCharArray() | Where-Object { [char]::IsLetterOrDigit($_) })
}
# StrictMode 2.0 下读取不存在的属性会抛错；注册表卸载键的 DisplayName/Publisher/InstallLocation
# 都可能缺失，必须走这个安全读取器。
function Get-Prop($Obj, [string]$Name) {
    if ($null -eq $Obj) { return $null }
    $pi = $Obj.PSObject.Properties[$Name]
    if ($null -ne $pi) { return $pi.Value }
    return $null
}
function Get-InstalledNameSet {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    $keys = @(
      'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
      'HKLM:\SOFTWARE\Wow6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
      'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach ($k in $keys) {
        foreach ($sub in (Get-ChildItem $k -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty $sub.PSPath -ErrorAction SilentlyContinue
            $cands = @($sub.PSChildName, (Get-Prop $p 'DisplayName'), (Get-Prop $p 'Publisher'))
            $inst = Get-Prop $p 'InstallLocation'
            if ($inst) { $cands += (Split-Path (Get-NormPath $inst) -Leaf) }
            foreach ($c in $cands) {
                $n = Get-Normalized $c
                if ($n.Length -ge 3) { [void]$set.Add($n) }
                foreach ($w in ($c -split "[ ._,()\-]")) {
                    $nw = Get-Normalized $w
                    if ($nw.Length -ge 4) { [void]$set.Add($nw) }
                }
            }
        }
    }
    foreach ($pk in (Get-ChildItem (Join-Path $L 'Packages') -Directory -ErrorAction SilentlyContinue)) {
        $head = ($pk.Name -split '_')[0]
        $n = Get-Normalized $head
        if ($n.Length -ge 3) { [void]$set.Add($n) }
    }
    foreach ($rf in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $L 'Programs'))) {
        foreach ($d in (Get-ChildItem $rf -Directory -ErrorAction SilentlyContinue)) {
            $n = Get-Normalized $d.Name
            if ($n.Length -ge 3) { [void]$set.Add($n) }
        }
    }
    # 用 @(…) 强制展开为真数组：`return ,$set` 会让调用方 foreach 拿到整个集合对象，
    # 「已安装」交叉验证随之退化成一次无意义比较 —— 那会把已安装软件误判成残留。
    # 不用 .ToArray()：它对实际类型有假设，一旦上游变化就整脚本崩掉。
    return @($set)
}
function Test-BelongsInstalled([string]$name, $set) {
    $n = Get-Normalized $name
    if ($n.Length -lt 4) { return $true }          # 太短，一律当作"属于已安装"从而排除
    foreach ($x in $set) {
        if ($x.Length -lt 3) { continue }
        if ($n.Contains($x) -or $x.Contains($n)) { return $true }
    }
    return $false
}
function Find-Leftover {
    $set = Get-InstalledNameSet
    $roots = @($L, $R, (Join-Path (Split-Path $L -Parent) 'LocalLow'))
    $now = [DateTime]::UtcNow
    foreach ($rt in $roots) {
        if (-not (Test-Path -LiteralPath $rt)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $rt -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($d.Name.StartsWith('.') -or $d.Name.StartsWith('{')) { continue }   # 点目录常存存档
            if ($d.Name -in $Never) { continue }
            if (($d.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (($d.Attributes -band [IO.FileAttributes]::System) -ne 0) { continue }
            if (Test-BelongsInstalled $d.Name $set) { continue }
            $m = Measure-Tree -Path $d.FullName
            if ($m.Bytes -lt 50MB) { continue }
            if (($now - $m.Newest).TotalDays -lt 90) { continue }
            $parent = Split-Path $d.FullName -Parent
            $loc = Split-Path $parent -Leaf
            [pscustomobject]@{ Name = $d.Name; Path = $d.FullName; Bytes = $m.Bytes; Files = $m.Files;
                               Newest = $m.Newest; Loc = $loc }
        }
    }
}

# ---------- 类别表 ----------
# Tier: Safe / Rebuilds / Check / Keep      Default: 是否自动进入待清理清单
$items = New-Object System.Collections.Generic.List[object]

# ---------- 缓存位置必须「问工具」，不能硬编码 ----------
# 实测教训：包管理器缓存经常被重定向到别的卷（`npm config get cache` 可返回完全不在
# %LOCALAPPDATA% 下的路径），此时按 %LOCALAPPDATA% 硬编码只能测到残余的几十字节，
# 整块占用就此消失。上游 krezio 同样写死 Env.L("npm-cache","_cacache")，在配过
# NPM_CONFIG_CACHE / PIP_CACHE_DIR / GRADLE_USER_HOME 的机器上会整块漏报。
# 故本脚本一律先问工具自身，再退回默认路径。
$script:UnresolvedCaches = @()
$script:ProbeErrors = @()
function Resolve-CacheDir {
    param([string[]]$EnvVars, [string]$Query, [string]$Fallback)
    foreach ($e in $EnvVars) {
        $v = Get-Item "env:$e" -ErrorAction SilentlyContinue
        if ($v -and $v.Value -and (Test-Path -LiteralPath $v.Value)) { return $v.Value }
    }
    if ($Query) {
        $first = ($Query -split ' ')[0]
        if (Get-Command $first -ErrorAction SilentlyContinue) {
            try {
                # 陷阱：`cmd /c ... | Select-Object -First 1` 会提前终止原生命令管道，
                # 在 $ErrorActionPreference='Stop' 下抛 PipelineStoppedException 被 catch 吞掉，
                # 于是探测静默失败、退回错误路径（本机实测因此漏掉 691 MB 的 npm 缓存）。
                # 必须先收全量输出，再取首行。
                $all = @(cmd /c "$Query 2>nul")
                if ($all.Count -gt 0 -and $all[0]) {
                    $o = ([string]$all[0]).Trim()
                    if ($o -and (Test-Path -LiteralPath $o)) { return $o }
                    $script:ProbeErrors += "query '$Query' returned non-path: '$o'"
                } else {
                    $script:ProbeErrors += "query '$Query' returned nothing"
                }
            } catch {
                $script:ProbeErrors += "query '$Query' threw: $($_.Exception.Message)"
            }
        }
    }
    if ($Fallback -and (Test-Path -LiteralPath $Fallback)) { return $Fallback }
    return $null
}
$script:PkgSpecs = @(
      @{ n='npm';    env=@('NPM_CONFIG_CACHE','npm_config_cache'); q='npm config get cache'; fb=(Join-Path $L 'npm-cache'); sub=@('_cacache') },
      @{ n='pip';    env=@('PIP_CACHE_DIR');   q='pip cache dir';  fb=(Join-Path $L 'pip\Cache'); sub=@() },
      @{ n='yarn';   env=@('YARN_CACHE_FOLDER'); q='';             fb=(Join-Path $L 'Yarn\Cache'); sub=@() },
      @{ n='nuget';  env=@('NUGET_PACKAGES');   q='';              fb=(Join-Path $L 'NuGet\v3-cache'); sub=@() },
      @{ n='gradle'; env=@('GRADLE_USER_HOME'); q='';              fb=(Join-Path $UP '.gradle'); sub=@('caches') },
      @{ n='conda';  env=@('CONDA_PKGS_DIRS');  q='';              fb=(Join-Path $UP '.conda'); sub=@('pkgs') },
      @{ n='cargo';  env=@('CARGO_HOME');       q='';              fb=(Join-Path $UP '.cargo'); sub=@('registry') }
    )
function Add-Item {
    param([string]$Cat, [string]$Name, [string]$Path, [string]$Tier, [bool]$Default,
          [string]$Reason, [string]$Action, $MinAgeDays)
    if ([string]::IsNullOrEmpty($Path)) { return }
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $ma = $null
    if ($null -ne $MinAgeDays) { $ma = [TimeSpan]::FromDays([double]$MinAgeDays) }
    $m = Measure-Tree -Path $Path -MinAge $ma
    if ($m.Bytes -le 0 -and $m.Files -le 0) { return }
    $items.Add([pscustomobject]@{
        Category = $Cat; Name = $Name; Path = $Path; Bytes = $m.Bytes; Files = $m.Files
        Newest = $(if ($m.Newest -eq [DateTime]::MinValue) { $null } else { $m.Newest })
        Tier = $Tier; Default = $Default; Reason = $Reason; Action = $Action
    })
}

$chromeRoots = @(
    (Join-Path $L 'Google\Chrome\User Data'), (Join-Path $L 'Microsoft\Edge\User Data'),
    (Join-Path $L 'BraveSoftware\Brave-Browser\User Data'), (Join-Path $L 'Vivaldi\User Data'),
    (Join-Path $L 'Chromium\User Data'))
foreach ($ud in $chromeRoots) {
    if (-not (Test-Path $ud)) { continue }
    foreach ($g in @('ShaderCache','GrShaderCache','GraphiteDawnCache')) {
        Add-Item 'browser' (Split-Path (Split-Path $ud -Parent) -Leaf) (Join-Path $ud $g) 'Safe' $true `
            '网站的本地副本。登录状态不受影响，只是部分网站首次打开可能略慢。' 'Delete' $null
    }
    foreach ($pf in (Get-ChildItem $ud -Directory -ErrorAction SilentlyContinue)) {
        if (-not ($pf.Name -eq 'Default' -or $pf.Name -eq 'Guest Profile' -or $pf.Name.StartsWith('Profile '))) { continue }
        foreach ($c in @('Cache','Code Cache','GPUCache')) {
            Add-Item 'browser' $pf.Name (Join-Path $pf.FullName $c) 'Safe' $true `
                '网站的本地副本。登录状态不受影响，只是部分网站首次打开可能略慢。' 'Delete' $null
        }
    }
}
foreach ($pp in (Get-ChildItem (Join-Path $L 'Mozilla\Firefox\Profiles') -Directory -ErrorAction SilentlyContinue)) {
    Add-Item 'browser' 'Firefox' (Join-Path $pp.FullName 'cache2') 'Safe' $true '网站的本地副本。登录状态不受影响。' 'Delete' $null
}
Add-Item 'browser' 'Opera' (Join-Path $L 'Opera Software\Opera Stable\Cache') 'Safe' $true '网站的本地副本。登录状态不受影响。' 'Delete' $null

# 注意：DSH 等 agent 沙箱会把 $env:TEMP 重写为 %LOCALAPPDATA%\Temp\dsh-XXXX 这样的
# **每次调用独立的私有目录**。用它当"用户临时目录"会测到接近 0 的空气，导致整类漏报。
# 必须显式取 %LOCALAPPDATA%\Temp 本体。
Add-Item 'temp' 'User temp' (Join-Path $L 'Temp') 'Safe' $true '应用工作时产生却忘记清理的残留。仅清理超过一天的文件。' 'Delete' 1

foreach ($a in @(
  @{n='Discord';p=@('discord','discordptb','discordcanary')}, @{n='Slack';p=@('Slack')},
  @{n='Teams (classic)';p=@('Microsoft\Teams')}, @{n='VS Code';p=@('Code')})) {
    foreach ($d in $a.p) {
        foreach ($c in @('Cache','Code Cache','GPUCache')) {
            Add-Item 'apps' $a.n (Join-Path $R (Join-Path $d $c)) 'Safe' $true '需要时应用会自动重建。' 'Delete' $null
        }
    }
}
foreach ($l in @('Spotify\Browser','Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView','EpicGamesLauncher\Saved','Steam\htmlcache')) {
    Add-Item 'apps' (Split-Path $l -Leaf) (Join-Path $L $l) 'Safe' $true '缓存，需要时自动重建。' 'Delete' $null
}
# 包管理器缓存：位置由工具自身决定，且重建代价差异极大 → 一律 Check / 不预选。
# 内联展开（不走「函数返回集合」）：List[object] 经 @() 返回在本机抛 ArgumentException，
# 而这类失败会静默吃掉整条缓存探测，得不偿失。
foreach ($s in $script:PkgSpecs) {
    $root = Resolve-CacheDir -EnvVars $s.env -Query $s.q -Fallback $s.fb
    if (-not $root) { $script:UnresolvedCaches += $s.n; continue }
    $probe = $root
    foreach ($sub in $s.sub) { $probe = Join-Path $probe $sub }
    # 子结构因工具版本而异。**绝不静默丢弃**：退回报 root，宁可粗也不假装没有。
    if (-not (Test-Path -LiteralPath $probe)) { $probe = $root }
    if (Test-Path -LiteralPath $probe) {
        Add-Item 'dev' $s.n $probe 'Check' $false `
            ('包管理器缓存，位置取自工具自身配置（' + $probe + '）。删了能重新下载，但会明显拖慢下一次构建，需你确认。') 'Delete' $null
    } else {
        $script:UnresolvedCaches += ($s.n + ' (path unreadable)')
    }
}
foreach ($g in @('Battle.net','Electronic Arts\EA Desktop','Ubisoft Game Launcher','Riot Games\Riot Client','GOG.com\Galaxy')) {
    foreach ($c in (Find-ChromiumCache -Root (Join-Path $L $g))) {
        Add-Item 'apps' (Split-Path $g -Parent) $c 'Safe' $true '启动器内嵌浏览器缓存；只清缓存，绝不碰登录态与游戏数据。' 'Delete' $null
    }
}

foreach ($s in @('D3DSCache','NVIDIA\DXCache','NVIDIA\GLCache','NVIDIA Corporation\NV_Cache','AMD\DxCache','AMD\VkCache','Intel\ShaderCache')) {
    Add-Item 'shaders' $s (Join-Path $L $s) 'Safe' $false '显卡预先编译好的画面数据，会自动重建；只是下次启动初期可能稍有卡顿。' 'Delete' $null
}
Add-Item 'crash' 'App crash dumps' (Join-Path $L 'CrashDumps') 'Safe' $true '应用崩溃时 Windows 保存的报告，只有开发者用得上。' 'Delete' $null
Add-Item 'crash' 'WER (user)' (Join-Path $L 'Microsoft\Windows\WER') 'Safe' $true '崩溃报告存档，只有开发者用得上。' 'Delete' $null
# 回收站：用真实的每卷 $Recycle.Bin 目录测体积（上游用的是 shell 命名空间别名，
# 那不是文件系统路径，误送删除函数会静默失败）。清空动作在 clean.ps1 里走专用 API。
foreach ($dv in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null })) {
    $bin = ($dv.Name + ':\`$Recycle.Bin')
    if (Test-Path -LiteralPath $bin) {
        $m = Measure-Tree -Path $bin -MaxDepth 8
        if ($m.Bytes -gt 0) {
            $items.Add([pscustomobject]@{ Category='recycle'; Name=('Recycle Bin ('+$dv.Name+')'); Path=$bin
                Bytes=$m.Bytes; Files=$m.Files; Newest=$m.Newest; Tier='Safe'; Default=$true
                Reason='你已经删除的内容；清空后空间才真正释放。'
                Action='EmptyRecycleBin' })
        }
    }
}

# 系统类：一律 Check（上游把它们放在 Safe+默选+免确认，本 skill 有意降级）
foreach ($w in @('SoftwareDistribution\Download','Temp','Minidump')) {
    Add-Item 'windows' $w (Join-Path $W $w) 'Check' $false 'Windows 已安装却仍备用保留的更新文件/临时文件。请确认当前没有正在进行的更新或排障。' 'Delete' $(if ($w -eq 'Temp') { 1 } else { $null })
}
if ($Elevated) {
    Add-Item 'windows' 'MEMORY.DMP' (Join-Path $W 'MEMORY.DMP') 'Check' $false '内核崩溃转储：若正在排查蓝屏，它是唯一证据。' 'Delete' $null
} else {
    $items.Add([pscustomobject]@{ Category='windows'; Name='(需要管理员)'; Path=''; Bytes=0; Files=0; Newest=$null;
        Tier='Check'; Default=$false; Reason='这些文件被 Windows 锁定。以管理员身份重跑才能检查。'; Action='Blocked' })
}

# Downloads 两类
$dl = Join-Path $UP 'Downloads'
if (Test-Path $dl) {
    $cut7 = (Get-Date).AddDays(-7); $cut30 = (Get-Date).AddDays(-30)
    $ext = @('.exe','.msi','.msix','.msixbundle','.appx','.appxbundle')
    foreach ($fi in (Get-ChildItem -LiteralPath $dl -File -Force -ErrorAction SilentlyContinue)) {
        $t = $fi.CreationTime; if ($fi.LastWriteTime -gt $t) { $t = $fi.LastWriteTime }
        if ($fi.LastAccessTime -gt $t) { $t = $fi.LastAccessTime }
        if ($ext -contains $fi.Extension -and $t -lt $cut7) {
            $items.Add([pscustomobject]@{ Category='installers'; Name=$fi.Name; Path=$fi.FullName; Bytes=$fi.Length;
                Files=1; Newest=$fi.LastWriteTimeUtc; Tier='Check'; Default=$false
                Reason='很可能早已运行过的安装程序；解压文件夹里的 .exe 多为便携应用，不在列。'; Action='Recycle' })
        }
        elseif ($fi.Length -ge 250MB -and $t -lt $cut30) {
            $items.Add([pscustomobject]@{ Category='downloads'; Name=$fi.Name; Path=$fi.FullName; Bytes=$fi.Length;
                Files=1; Newest=$fi.LastWriteTimeUtc; Tier='Check'; Default=$false
                Reason='超过一个月未动过的大文件（按最后访问/修改估计，该时间戳在部分卷上不可靠）。'; Action='Recycle' })
        }
    }
}

foreach ($lv in Find-Leftover) {
    $items.Add([pscustomobject]@{ Category='leftovers'; Name=$lv.Name; Path=$lv.Path; Bytes=$lv.Bytes; Files=$lv.Files;
        Newest=$lv.Newest; Tier='Check'; Default=$false; Loc=$lv.Loc
        Reason=('机器判据：与已安装程序名不匹配、且 90 天以上未变动。名称匹配是双向子串的启发式（倾向于保留），因此可能判错——我不确定它是不是残留，请先确认这个软件确实不再使用；有些应用会特意留下存档或设置。'); Action='Recycle' })
}

# 开发机补充区（本 skill 外推，**非上游实现**，故一律 Check / 不预选）
foreach ($d in @('pnpm-store','pnpm-cache','.cache','.nv','Android','.vscode-shared')) {
    Add-Item 'dev' $d (Join-Path $L $d) 'Check' $false '开发缓存/数据：可再生性或归属不确定，需你确认。' 'Delete' $null
}
foreach ($d in @('.m2\repository','.cache')) {
    Add-Item 'dev' $d (Join-Path $UP $d) 'Check' $false '开发缓存：可再生，但重建代价高，需你确认。' 'Delete' $null
}

# Windows Installer 缓存：上游把它列进 Never 名单（不当残留、也不清），且它位于
# C:\ProgramData —— 本 skill 的禁区之内。因此**只报体积并交还 Windows**：
# 列入可删清单等于给出一个永远执行不了的承诺。
$pkgCache = Join-Path $env:ProgramData 'Package Cache'
if (Test-Path -LiteralPath $pkgCache) {
    $m = Measure-Tree -Path $pkgCache -MaxDepth 8
    if ($m.Bytes -gt 0) {
        $items.Add([pscustomobject]@{ Category='installer-cache'; Name='Package Cache'; Path=$pkgCache
            Bytes=$m.Bytes; Files=$m.Files; Newest=$m.Newest; Tier='Keep'; Default=$false
            Reason='Windows Installer 缓存：已装软件的修复、卸载与补丁可能依赖其中的 MSI/MSP。该位置在本 skill 的 ProgramData 禁区内，且删除会影响上述操作。若要回收，请走 Windows 自带的「设置 → 系统 → 存储 → 临时文件」，不由本 skill 执行。'
            Action='Handoff' })
    }
}
# 虚拟磁盘 / 模拟器镜像：只识别与归属，**永不删除、永不压缩**。
# 教训：只按 vhdx/avhdx 扩展名搜会漏掉 Android 模拟器的 .img（本机实测 16.08 GB），
# 因此模拟器/容器类改为**按目录整体归属**测量，扩展名匹配只作为其他位置的补充。
$diskDirs = @(
    (Join-Path $L 'Docker\wsl'), (Join-Path $L 'wsl'),
    (Join-Path $R 'apkstart\runtime\avd'), (Join-Path $R '.android\avd'),
    (Join-Path $env:ProgramData 'DockerDesktop'),
    (Join-Path $env:ProgramData 'Microsoft\Windows\Hyper-V'),
    'C:\Users\Public\Documents\Hyper-V\Virtual hard disks')
foreach ($v in $diskDirs) {
    if (-not (Test-Path -LiteralPath $v)) { continue }
    if ($v -match 'avd$') {
        # 每个 *.avd 是一台虚拟设备：整体归属明确，按目录报，不拆文件
        foreach ($av in (Get-ChildItem -LiteralPath $v -Directory -Force -ErrorAction SilentlyContinue)) {
            $m = Measure-Tree -Path $av.FullName -MaxDepth 6
            if ($m.Bytes -lt 100MB) { continue }
            $items.Add([pscustomobject]@{ Category='virtualdisk'; Name=$av.Name; Path=$av.FullName
                Bytes=$m.Bytes; Files=$m.Files; Newest=$m.Newest; Tier='Keep'; Default=$false
                Reason='Android 模拟器虚拟设备（.img/.qcow2 磁盘镜像 + 已装 App 与账号数据）。本 skill 不删不压缩：请在模拟器管理界面里删除 AVD，或先确认里面没有你唯一保存的数据。'
                Action='Handoff' })
        }
        continue
    }
    foreach ($f in (Get-ChildItem -LiteralPath $v -Recurse -Include '*.vhdx','*.avhdx','*.vhd','*.qcow2' -File -ErrorAction SilentlyContinue | Select-Object -First 12)) {
        $items.Add([pscustomobject]@{ Category='virtualdisk'; Name=$f.Name; Path=$f.FullName; Bytes=$f.Length; Files=1;
            Newest=$f.LastWriteTimeUtc; Tier='Keep'; Default=$false
            Reason='虚拟磁盘。本 skill 不删也不压缩；若归属不明，宁可不猜——请在其管理工具（Docker / WSL / Hyper-V）里处理。'; Action='Handoff' })
    }
}

if ($IncludeSpaceMap) {
    foreach ($dv in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null -and $_.Name -eq 'C' })) {
        foreach ($c in (Get-ChildItem (Join-Path $UP 'Desktop'), $UP -Directory -Force -ErrorAction SilentlyContinue | Select-Object -First 40)) {
            $m = Measure-Tree -Path $c.FullName -MaxDepth 6
            if ($m.Bytes -gt 500MB) {
                $items.Add([pscustomobject]@{ Category='spacemap'; Name=$c.Name; Path=$c.FullName; Bytes=$m.Bytes; Files=$m.Files;
                    Newest=$m.Newest; Tier='Check'; Default=$false; Reason='空间地图条目：仅作定位，不代为决定。'; Action='None' })
            }
        }
    }
}

# ---------- 汇总 ----------
$drives = @(Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Free -ne $null } |
    ForEach-Object { [pscustomobject]@{ Root = ($_.Name + ':\'); Used = $_.Used; Free = $_.Free } })

$byCat = $items | Group-Object Category | ForEach-Object {
    [pscustomobject]@{ Category = $_.Name; Count = $_.Count; Bytes = [long](($_.Group | Measure-Object Bytes -Sum).Sum) }
} | Sort-Object Bytes -Descending

$prev = $null
if ($Compare -and (Test-Path $Compare)) { $prev = Get-Content $Compare -Raw | ConvertFrom-Json }

$report = [pscustomobject]@{
    scanned_at = (Get-Date).ToUniversalTime().ToString('o')
    elevated   = $Elevated
    drives     = $drives
    safe_bytes = [long](($items | Where-Object { $_.Tier -in 'Safe','Rebuilds' -and $_.Default } | Measure-Object Bytes -Sum).Sum)
    review_bytes = [long](($items | Where-Object { $_.Tier -eq 'Check' } | Measure-Object Bytes -Sum).Sum)
    by_category = $byCat
    items = $items
    unresolved_caches = $script:UnresolvedCaches
    probe_errors      = $script:ProbeErrors
    snapshot_diff = $null
}

if ($prev) {
    $old = @{}; foreach ($i in $prev.items) { $old[$i.Path] = $i.Bytes }
    $diff = @()
    foreach ($i in $items) {
        if ($old.ContainsKey($i.Path)) {
            $d = $i.Bytes - $old[$i.Path]
            if ([Math]::Abs($d) -gt 100MB) { $diff += [pscustomobject]@{ Path=$i.Path; Before=$old[$i.Path]; After=$i.Bytes; Delta=$d } }
        } else { $diff += [pscustomobject]@{ Path=$i.Path; Before=$null; After=$i.Bytes; Delta=$i.Bytes } }
    }
    $report.snapshot_diff = ($diff | Sort-Object {[Math]::Abs($_.Delta)} -Descending | Select-Object -First 30)
}

Write-Output ''
Write-Output ("扫描完成：{0} 条候选 ｜ 可安全清理 {1} ｜ 需你判断 {2}（两个数字含义不同，不要合并成一个「可释放」）" -f `
    $items.Count, (Format-Bytes $report.safe_bytes), (Format-Bytes $report.review_bytes))
Write-Output ''
$byCat | Format-Table @{l='Category';e={$_.Category}}, Count, @{l='Size';e={Format-Bytes $_.Bytes}} -AutoSize

# 能力边界必须显式说出来，不得用一句"扫描完成"掩盖。
if ($script:UnresolvedCaches.Count -gt 0) {
    Write-Output ('未能定位的缓存（工具未安装或路径不可读）：' + ($script:UnresolvedCaches -join ', '))
}
if ($script:ProbeErrors.Count -gt 0) {
    Write-Output ('探测告警：' + (($script:ProbeErrors | Select-Object -First 4) -join ' | '))
}

if ($Out) { $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Out -Encoding UTF8; Write-Output "stage -> $Out" }
