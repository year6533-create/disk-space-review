
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'guard.ps1')
foreach ($fn in 'Get-ProtectedLayer','Test-PathGuard','Measure-Tree') {
  if (-not (Test-Path "function:\$fn")) { Write-Output "FATAL: $fn missing"; exit 1 }
}
$ws  = Join-Path $env:TEMP ('rt_' + [guid]::NewGuid().ToString('N').Substring(0,8))
$ext = Join-Path $env:TEMP ('rx_' + [guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Force -Path "$ws\sub","$ws\.net\Roomy\abc",$ext | Out-Null
Set-Content "$ws\junk.tmp"  -Value ('x'*3000) -NoNewline
Set-Content "$ws\fresh.tmp" -Value ('y'*5000) -NoNewline
Set-Content "$ws\sub\old.bin" -Value ('z'*7000) -NoNewline
Set-Content "$ws\.net\Roomy\abc\vcruntime_cor3.dll" -Value ('d'*90000) -NoNewline
Set-Content "$ext\sensitive.txt" -Value ('S'*8888) -NoNewline
cmd /c mklink /J "$ws\link" "$ext" > $null
$old = (Get-Date).AddDays(-60)
(Get-Item "$ws\junk.tmp").LastWriteTime = $old
(Get-Item "$ws\sub\old.bin").LastWriteTime = $old

$pass=0; $fail=0
function Assert-Guard([string]$path,[bool]$shouldBlock,[string]$label) {
  $blocked=$false; $msg=''
  try { Test-PathGuard -Path $path | Out-Null }
  catch { $msg=$_.Exception.Message; if ($msg -like '拒绝操作*') { $blocked=$true }
          else { Write-Output "   BUG  [$label] 非护栏异常: $msg"; $script:fail++; return } }
  if ($blocked -eq $shouldBlock) { Write-Output "   OK   [$label]"; $script:pass++ }
  else { Write-Output "   FAIL [$label] want-block=$shouldBlock got=$blocked :: $msg"; $script:fail++ }
}

Write-Output '== A. Measure-Tree：期望 15000 字节 / 3 文件 =='
$m = Measure-Tree -Path $ws
Write-Output ("   bytes={0} files={1}" -f $m.Bytes, $m.Files)
if ($m.Bytes -eq 15000 -and $m.Files -eq 3) { Write-Output '   OK'; $pass++ } else { Write-Output '   FAIL'; $fail++ }
Write-Output '== B. MinAge 30d：期望 10000 / 2 =='
$m2 = Measure-Tree -Path $ws -MinAge ([TimeSpan]::FromDays(30))
Write-Output ("   bytes={0} files={1}" -f $m2.Bytes, $m2.Files)
if ($m2.Bytes -eq 10000 -and $m2.Files -eq 2) { Write-Output '   OK'; $pass++ } else { Write-Output '   FAIL'; $fail++ }

Write-Output '== C. Tier B / 根 / 链接：必须拦截 =='
Assert-Guard 'C:\' $true '盘符根'
Assert-Guard 'C:\Windows' $true 'Windows'
Assert-Guard 'C:\Windows\Temp' $true 'Windows 子树'
Assert-Guard (Join-Path $env:SystemRoot 'System32\config') $true 'System32 子树(上游空隙)'
Assert-Guard $env:ProgramFiles $true 'Program Files'
Assert-Guard (Join-Path $env:ProgramFiles 'x') $true 'Program Files 子树'
Assert-Guard $env:ProgramData $true 'ProgramData'
Assert-Guard (Join-Path $env:ProgramData 'Package Cache') $true 'ProgramData 子树'
Assert-Guard (Join-Path $env:USERPROFILE 'Documents') $true 'Documents 本体'
Assert-Guard (Join-Path $env:USERPROFILE 'Documents\work\proj') $true 'Documents 子树'
Assert-Guard (Join-Path $env:USERPROFILE 'Pictures\a.png') $true 'Pictures 子树'
Assert-Guard 'C:\Users\Public' $true 'Public'
Assert-Guard (Join-Path $env:USERPROFILE 'OneDrive') $true 'OneDrive'
Assert-Guard '\\server\share\x' $true 'UNC'
Assert-Guard "$ws\.net" $true '.net'
Assert-Guard "$ws\link" $true 'junction 本体'
Assert-Guard "$ws\link\sensitive.txt" $true '穿过 junction'

Write-Output '== D. 必须放行（否则 skill 无可用清单）=='
Assert-Guard $ws $false 'temp 测试根'
Assert-Guard "$ws\sub" $false 'temp 子目录'
Assert-Guard (Join-Path $env:LOCALAPPDATA 'pip\Cache') $false '%LOCALAPPDATA%\pip\Cache'
Assert-Guard (Join-Path $env:LOCALAPPDATA 'npm-cache\_cacache') $false 'npm 缓存'
Assert-Guard (Join-Path $env:APPDATA 'Code\Cache') $false 'VS Code 缓存'
Assert-Guard (Join-Path $env:USERPROFILE 'Downloads\old-setup.exe') $false 'Downloads 里的单文件'
Assert-Guard (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Default\Cache') $false 'Chrome 缓存'

Write-Output '== E. Tier A 本体：必须拦截 =='
Assert-Guard $env:USERPROFILE $true '用户根'
Assert-Guard 'C:\Users' $true 'C:\Users'
Assert-Guard $env:LOCALAPPDATA $true 'AppData\Local 本体'
Assert-Guard $env:APPDATA $true 'AppData\Roaming 本体'
Assert-Guard (Join-Path $env:USERPROFILE 'Downloads') $true 'Downloads 本体'

Write-Output '== F. 本轮修复必须证明的行为 =='
# .net 不再只看末级名：中间层与深层文件都要拦
Assert-Guard "$ws\.net\Roomy\abc\vcruntime_cor3.dll" $true '.net 链中间层的文件'
Assert-Guard (Join-Path $env:TEMP 'zz\.net\app\x.dll') $true '.net 作为中间目录（TEMP 外）'
Assert-Guard 'C:\SomeApp\.net\runtime\8\x.dll' $true '.net 深层文件（dupes 实测曾放行）'
# ProgramData 降为 Tier A：本体仍拦，其下可再生缓存必须放行
Assert-Guard $env:ProgramData $true 'ProgramData 本体'
Assert-Guard (Join-Path $env:ProgramData 'NVIDIA Corporation\NV_Cache') $false 'ProgramData 下 NV_Cache（Scanner.cs:238）'
Assert-Guard (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive') $false 'ProgramData 下 WER（Scanner.cs:269）'
# 具名禁区：Package Cache 仍须硬拒
Assert-Guard (Join-Path $env:ProgramData 'Package Cache') $true 'Package Cache 本体'
Assert-Guard (Join-Path $env:ProgramData 'Package Cache\{abc}\x.msi') $true 'Package Cache 子项'

Write-Output ("`n== 总计 PASS={0} FAIL={1} ==" -f $pass,$fail)
cmd /c rmdir "$ws\link" > $null
Remove-Item $ws,$ext -Recurse -Force -ErrorAction SilentlyContinue
