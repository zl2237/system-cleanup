<#
.SYNOPSIS
  统一清理执行器（模块1/2/3 - 执行阶段）
.DESCRIPTION
  读取用户确认过的 PlanFile(JSON)，执行四类动作并写日志。自动 UAC 提权、注册表先备份、改完广播。
  执行前记录 C 盘剩余基线，执行后对比差值并输出 clean-result-*.json（可复核实际释放量）。
.PLANFILE 格式
  { "actions": [
      { "type": "removeEnv",       "scope": "User",    "name": "OLD_VAR" },
      { "type": "removePathEntry", "scope": "Machine", "entry": "D:\\gone\\bin" },
      { "type": "removeDir",       "path": "C:\\Users\\x\\AppData\\Local\\DeadSoft" },
      { "type": "cleanDir",        "path": "C:\\Windows\\Temp", "keepEmpty": true },
      { "type": "cleanDir",        "path": "C:\\Windows\\SoftwareDistribution\\Download",
        "stopServices": ["wuauserv","bits","dosvc"] },
      { "type": "dismCleanup",        "resetBase": false },
      { "type": "deleteShadowCopies", "all": true },
      { "type": "deleteShadowCopies", "deleteOldest": 2 },
      { "type": "disableReservedStorage" },
      { "type": "disableHibernate" }
  ] }
  keepEmpty 省略时默认 true(保留目录壳, Temp类系统位置必须保留); false 时清空后连目录本身一并移除
  path 支持通配符(如 ...\User Data\*\Cache)，执行器会展开后再逐个清理
  stopServices 可选：清理前后自动暂停/恢复这些服务（需管理员），用于更新缓存等被占用的目录
  dismCleanup: DISM StartComponentCleanup 清理 WinSxS；resetBase=true 额外执行 ResetBase(之后不可卸载已安装更新)
  deleteShadowCopies: all=true 删除全部还原点/卷影副本; deleteOldest=N 只删最旧 N 个
  disableReservedStorage: 关闭 Windows 保留存储; disableHibernate: powercfg /h off(会删除 hiberfil.sys)
  以上四类动作均需管理员，且耗时长，执行前确认用户已关闭相关软件
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File clean-executor.ps1 -PlanFile plan.json -OutDir report
#>
param(
    [Parameter(Mandatory = $true)][string]$PlanFile,
    [string]$OutDir = "$env:USERPROFILE\Desktop\cleanup-report-$(Get-Date -Format 'yyyyMMdd')"
)
$ErrorActionPreference = 'Continue'

$plan = Get-Content $PlanFile -Raw -Encoding UTF8 | ConvertFrom-Json
$planActions = @($plan.actions)
$needAdmin = $false
foreach ($a in $planActions) {
    if ($a.scope -eq 'Machine') { $needAdmin = $true }
    if ($a.stopServices) { $needAdmin = $true }
    if ($a.type -in 'dismCleanup','deleteShadowCopies','disableReservedStorage','disableHibernate') { $needAdmin = $true }
    if ($a.path -and ($a.path -like "$env:ProgramFiles*" -or $a.path -like "${env:ProgramFiles(x86)}*" -or $a.path -like 'C:\ProgramData*' -or $a.path -like 'C:\Windows*')) { $needAdmin = $true }
}
if ($needAdmin) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -PlanFile `"$PlanFile`" -OutDir `"$OutDir`""
        exit
    }
    # 提权窗口防误点暂停
    Add-Type -Namespace K32 -Name Con -MemberDefinition '[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int h); [DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint m); [DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint m);'
    $hh = [K32.Con]::GetStdHandle(-10); $mm = 0
    [void][K32.Con]::GetConsoleMode($hh, [ref]$mm)
    [void][K32.Con]::SetConsoleMode($hh, ($mm -band (-bnot 0x40)) -bor 0x80)
}
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$stamp = Get-Date -Format 'HHmmss'
$logPath = "$OutDir\clean-log-$stamp.txt"
$log = New-Object System.Collections.Generic.List[string]
function Log($m, $c = 'Gray') { Write-Host $m -ForegroundColor $c; $script:log.Add($m) }

function Get-SizeBytes($p) {
    $s = 0
    Get-ChildItem -LiteralPath $p -Recurse -Force -File -EA SilentlyContinue | ForEach-Object { $s += $_.Length }
    return $s
}
# 展开通配符；展开不到但字面存在时按字面处理
function Resolve-Targets($p) {
    $r = @(Resolve-Path -Path $p -EA SilentlyContinue | ForEach-Object { $_.Path })
    if ($r.Count -eq 0 -and (Test-Path -LiteralPath $p)) { $r = @($p) }
    return ,$r
}

$freeBefore = [math]::Round((Get-PSDrive C).Free/1GB, 2)
Log ("[基线] 清理前 C盘剩余 {0} GB" -f $freeBefore) 'Cyan'

# 涉及环境变量的动作：先 reg export 备份
$hasEnvAction = @($planActions | Where-Object { $_.type -in 'removeEnv','removePathEntry' }).Count -gt 0
if ($hasEnvAction) {
    $bakUser = "$OutDir\backup-env-User.reg"
    $bakMachine = "$OutDir\backup-env-Machine.reg"
    reg.exe export 'HKCU\Environment' $bakUser /y | Out-Null
    reg.exe export 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' $bakMachine /y | Out-Null
    Log "[备份] $bakUser / $bakMachine (双击.reg可还原,Machine需管理员)" 'Green'
}

$opt = [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
$done = 0; $fail = 0
$results = New-Object System.Collections.Generic.List[object]

foreach ($a in $planActions) {
    switch ($a.type) {
        'removeEnv' {
            $root = if ($a.scope -eq 'Machine') { [Microsoft.Win32.Registry]::LocalMachine } else { [Microsoft.Win32.Registry]::CurrentUser }
            $sub = if ($a.scope -eq 'Machine') { 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' } else { 'Environment' }
            $k = $root.OpenSubKey($sub, $true)
            if ($k) { $k.DeleteValue($a.name, $false); $k.Close(); Log "[env 删变量][$($a.scope)] $($a.name)" 'Green'; $done++ }
            else { Log "[env 失败] 打不开注册表 $($a.scope)" 'Red'; $fail++ }
        }
        'removePathEntry' {
            $root = if ($a.scope -eq 'Machine') { [Microsoft.Win32.Registry]::LocalMachine } else { [Microsoft.Win32.Registry]::CurrentUser }
            $sub = if ($a.scope -eq 'Machine') { 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' } else { 'Environment' }
            $k = $root.OpenSubKey($sub, $true)
            if ($k) {
                $raw = $k.GetValue('Path', '', $opt)
                $kept = @()
                foreach ($e in ($raw -split ';')) {
                    if ([string]::IsNullOrWhiteSpace($e)) { continue }
                    if ($e.Trim() -ieq $a.entry.Trim()) { continue }
                    $kept += $e
                }
                $k.SetValue('Path', ($kept -join ';'), [Microsoft.Win32.RegistryValueKind]::ExpandString)
                $k.Close(); Log "[env 删PATH条目][$($a.scope)] $($a.entry)" 'Green'; $done++
            } else { Log "[env 失败] $($a.entry)" 'Red'; $fail++ }
        }
        'removeDir' {
            $targets = Resolve-Targets $a.path
            if ($targets.Count -eq 0) { Log "[目录 不存在] $($a.path)" 'DarkGray' }
            else {
                $freed = [int64]0
                foreach ($tp in $targets) {
                    $before = Get-SizeBytes $tp
                    Remove-Item -LiteralPath $tp -Recurse -Force -EA SilentlyContinue
                    if (Test-Path -LiteralPath $tp) {
                        $after = Get-SizeBytes $tp
                        $freed += ($before - $after)
                        Log ("[目录 部分占用未删尽] {0} 剩余约 {1} MB" -f $tp, [math]::Round($after/1MB,1)) 'Yellow'
                        $fail++
                    } else {
                        $freed += $before
                        Log ("[目录 已删] {0}  ({1} MB)" -f $tp, [math]::Round($before/1MB,1)) 'Green'
                        $done++
                    }
                }
                $results.Add([PSCustomObject]@{ type='removeDir'; target=$a.path; freedMB=[math]::Round($freed/1MB,1) })
            }
        }
        'cleanDir' {
            $targets = Resolve-Targets $a.path
            if ($targets.Count -eq 0) { Log "[清空] 不存在 $($a.path)" 'DarkGray' }
            else {
                $keep = $true
                if ($null -ne $a.keepEmpty) { $keep = [bool]$a.keepEmpty }

                # 需要时暂停服务（更新缓存/传递优化等被占用目录）
                $services = @($a.stopServices | Where-Object { $_ })
                $restart = @()
                foreach ($sn in $services) {
                    $svc = Get-Service -Name $sn -EA SilentlyContinue
                    if ($svc -and $svc.Status -eq 'Running') {
                        try { Stop-Service -Name $sn -Force -EA Stop; $restart += $sn; Log "[服务] 已暂停 $sn" 'Yellow' }
                        catch { Log "[服务] 无法暂停 $sn（可能未提权或被策略限制）" 'Red' }
                    }
                }
                if ($restart.Count -gt 0) { Start-Sleep -Seconds 2 }

                $freed = [int64]0
                try {
                    foreach ($tp in $targets) {
                        $before = Get-SizeBytes $tp
                        Get-ChildItem -LiteralPath $tp -Recurse -Force -EA SilentlyContinue |
                            Where-Object { -not $_.PSIsContainer } |
                            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -EA SilentlyContinue }
                        if (-not $keep) { Remove-Item -LiteralPath $tp -Recurse -Force -EA SilentlyContinue }
                        $after = Get-SizeBytes $tp
                        $freed += ($before - $after)
                        if ($after -gt 0) {
                            Log ("[清空] {0}  释放约 {1} MB（剩余 {2} MB 可能被占用）" -f $tp, [math]::Round(($before-$after)/1MB,1), [math]::Round($after/1MB,1)) 'Yellow'
                            $fail++
                        } else {
                            Log ("[清空] {0}  释放约 {1} MB" -f $tp, [math]::Round(($before-$after)/1MB,1)) 'Green'
                            $done++
                        }
                    }
                } finally {
                    foreach ($sn in $restart) { Start-Service -Name $sn -EA SilentlyContinue; Log "[服务] 已恢复 $sn" 'Yellow' }
                }
                $results.Add([PSCustomObject]@{ type='cleanDir'; target=$a.path; freedMB=[math]::Round($freed/1MB,1) })
            }
        }
        'dismCleanup' {
            $dismArgs = @('/Online', '/Cleanup-Image', '/StartComponentCleanup')
            $resetBase = [bool]$a.resetBase
            if ($resetBase) { $dismArgs += '/ResetBase' }
            Log ("[DISM] 开始组件存储清理{0}（耗时较长，请勿关闭窗口）..." -f $(if ($resetBase) { '（含 ResetBase，完成后无法卸载已安装更新）' } else { '' })) 'Yellow'
            $out = & dism.exe @dismArgs 2>&1 | ForEach-Object { $_.ToString() }
            $code = $LASTEXITCODE
            $out | Select-Object -Last 6 | ForEach-Object { Log "  $_" 'DarkGray' }
            if ($code -eq 0) { Log '[DISM] 组件存储清理完成' 'Green'; $done++ }
            else { Log "[DISM] 执行失败，退出码 $code" 'Red'; $fail++ }
            $results.Add([PSCustomObject]@{ type = 'dismCleanup'; target = 'WinSxS'; resetBase = $resetBase; exitCode = $code })
        }
        'deleteShadowCopies' {
            if ($a.all) {
                Log '[卷影] 正在删除全部系统还原点/卷影副本...' 'Yellow'
                $out = & vssadmin.exe delete shadows /all /quiet 2>&1 | ForEach-Object { $_.ToString() }
                $code = $LASTEXITCODE
                $out | Select-Object -Last 3 | ForEach-Object { Log "  $_" 'DarkGray' }
                if ($code -eq 0) { Log '[卷影] 已删除全部卷影副本' 'Green'; $done++ }
                else { Log "[卷影] 删除失败，退出码 $code" 'Red'; $fail++ }
                $results.Add([PSCustomObject]@{ type = 'deleteShadowCopies'; target = 'all'; exitCode = $code })
            } elseif ($a.deleteOldest) {
                $n = [int]$a.deleteOldest
                $copies = @(Get-CimInstance -ClassName Win32_ShadowCopy -EA SilentlyContinue | Sort-Object InstallDate | Select-Object -First $n)
                if ($copies.Count -eq 0) { Log '[卷影] 没有可删除的卷影副本' 'DarkGray' }
                else {
                    $removed = 0
                    foreach ($c in $copies) {
                        try { Remove-CimInstance -InputObject $c -EA Stop; $removed++ }
                        catch { Log "[卷影] 删除失败: $($c.ID)" 'Red' }
                    }
                    Log "[卷影] 已删除最旧 $removed 个卷影副本（请求 $n 个）" 'Green'
                    if ($removed -gt 0) { $done++ } else { $fail++ }
                    $results.Add([PSCustomObject]@{ type = 'deleteShadowCopies'; target = 'oldest'; requested = $n; removed = $removed })
                }
            } else {
                Log '[卷影] 计划未指定 all 或 deleteOldest，跳过' 'Yellow'; $fail++
            }
        }
        'disableReservedStorage' {
            Log '[保留存储] 正在关闭 Windows 保留存储...' 'Yellow'
            $out = & dism.exe /Online /Set-ReservedStorageState /State:Disabled 2>&1 | ForEach-Object { $_.ToString() }
            $code = $LASTEXITCODE
            $out | Select-Object -Last 4 | ForEach-Object { Log "  $_" 'DarkGray' }
            if ($code -eq 0) { Log '[保留存储] 已关闭' 'Green'; $done++ }
            else { Log "[保留存储] 关闭失败，退出码 $code" 'Red'; $fail++ }
            $results.Add([PSCustomObject]@{ type = 'disableReservedStorage'; target = 'ReservedStorage'; exitCode = $code })
        }
        'disableHibernate' {
            Log '[休眠] 正在关闭休眠（将删除 hiberfil.sys）...' 'Yellow'
            & powercfg.exe /hibernate off 2>&1 | Out-Null
            $code = $LASTEXITCODE
            if ($code -eq 0) { Log '[休眠] 已关闭，hiberfil.sys 释放约等于内存容量' 'Green'; $done++ }
            else { Log "[休眠] 关闭失败，退出码 $code" 'Red'; $fail++ }
            $results.Add([PSCustomObject]@{ type = 'disableHibernate'; target = 'hiberfil.sys'; exitCode = $code })
        }
        default { Log "[跳过] 未知类型 $($a.type)" 'Yellow' }
    }
}

# 广播环境变量变更
if ($hasEnvAction) {
    Add-Type -Namespace Win32 -Name NM -MemberDefinition '[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);'
    [UIntPtr]$rr = [UIntPtr]::Zero
    [void][Win32.NM]::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$rr)
}

$freeAfter = [math]::Round((Get-PSDrive C).Free/1GB, 2)
$delta = [math]::Round($freeAfter - $freeBefore, 2)
$freedSum = ($results | Measure-Object freedMB -Sum).Sum
if ($null -eq $freedSum) { $freedSum = 0 }
$freedSumMB = [math]::Round($freedSum, 1)
Log ""
Log ("[结果] C盘剩余 {0} GB -> {1} GB，本次变化 {2}{3} GB" -f $freeBefore, $freeAfter, $(if ($delta -ge 0) { '+' } else { '' }), $delta) 'Cyan'
Log ("[校验] 计划 {0} 项 / 成功 {1} / 失败或部分 {2}；动作累计删除 {3} MB" -f $planActions.Count, $done, $fail, $freedSumMB) 'Cyan'
Log "提示: 若「实际变化」明显小于「动作累计」，通常是文件仍被进程占用——目录已清空，但空间要等进程退出或重启后才归还（浏览器缓存、Temp 最常见）；日志中已标注部分占用项。" 'DarkGray'

$summary = [PSCustomObject]@{
    generatedAt = (Get-Date -Format 's')
    freeBeforeGB = $freeBefore
    freeAfterGB = $freeAfter
    deltaGB = $delta
    planned = $planActions.Count
    success = $done
    failedOrPartial = $fail
    deletedMB = $freedSumMB
    actions = $results
}
[IO.File]::WriteAllText("$OutDir\clean-result-$stamp.json", ($summary | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))

$log | Out-String | Out-File $logPath -Encoding utf8
Write-Host "日志: $logPath"
