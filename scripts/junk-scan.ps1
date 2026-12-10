<#
.SYNOPSIS
  扫描全盘可删除的垃圾文件（模块3 - 扫描阶段，只读不删）
.DESCRIPTION
  白名单制：只统计公认的可清理位置，不越界。每项带安全等级与权限状态。
  非管理员运行时，系统级目录会标记为「受限」而不是静默记为 0。
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File junk-scan.ps1 -OutDir "$env:USERPROFILE\Desktop\cleanup-report"
#>
param([string]$OutDir = "$env:USERPROFILE\Desktop\cleanup-report-$(Get-Date -Format 'yyyyMMdd')",
      [string]$HomeDir = $env:USERPROFILE)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$targets = @(
    # 临时文件 / 系统缓存
    @{ Name='Windows临时文件';   Path='C:\Windows\Temp';                          Level='safe';        NeedsAdmin=$true },
    @{ Name='用户临时文件';      Path="$HomeDir\AppData\Local\Temp";                 Level='safe';        NeedsAdmin=$false },
    @{ Name='Windows更新缓存';   Path='C:\Windows\SoftwareDistribution\Download'; Level='safe';        NeedsAdmin=$true },
    @{ Name='传递优化缓存';      Path='C:\Windows\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache'; Level='safe'; NeedsAdmin=$true },
    @{ Name='系统错误报告WER';   Path='C:\ProgramData\Microsoft\Windows\WER';      Level='safe';        NeedsAdmin=$true },
    @{ Name='用户错误报告WER';   Path="$HomeDir\AppData\Local\Microsoft\Windows\WER"; Level='safe';       NeedsAdmin=$false },
    @{ Name='系统小型转储';      Path='C:\Windows\Minidump';                      Level='safe';        NeedsAdmin=$true },
    @{ Name='内存转储MEMORY';    Path='C:\Windows\MEMORY.DMP';                    Level='safe';        NeedsAdmin=$true },
    @{ Name='内核实时报告';      Path='C:\Windows\LiveKernelReports';              Level='safe';        NeedsAdmin=$true },
    @{ Name='用户崩溃转储';      Path="$HomeDir\AppData\Local\CrashDumps";           Level='safe';        NeedsAdmin=$false },
    @{ Name='DirectX着色器缓存'; Path="$HomeDir\AppData\Local\D3DSCache";            Level='safe';        NeedsAdmin=$false },
    @{ Name='缩略图图标缓存';    Path="$HomeDir\AppData\Local\Microsoft\Windows\Explorer"; Level='safe-thumb'; NeedsAdmin=$false },
    @{ Name='Prefetch预读取';    Path='C:\Windows\Prefetch';                      Level='caution';     NeedsAdmin=$true },
    @{ Name='CBS系统日志';       Path='C:\Windows\Logs\CBS';                      Level='caution';     NeedsAdmin=$true },
    @{ Name='回收站';            Path='C:\$Recycle.Bin';                          Level='recycle';     NeedsAdmin=$true },
    # 浏览器（Service Worker / GPU / 媒体缓存才是实际大头）
    @{ Name='Edge缓存';          Path="$HomeDir\AppData\Local\Microsoft\Edge\User Data\*\Cache";                         Level='safe'; NeedsAdmin=$false },
    @{ Name='Edge代码缓存';      Path="$HomeDir\AppData\Local\Microsoft\Edge\User Data\*\Code Cache";                    Level='safe'; NeedsAdmin=$false },
    @{ Name='Edge ServiceWorker';Path="$HomeDir\AppData\Local\Microsoft\Edge\User Data\*\Service Worker\CacheStorage"; Level='safe'; NeedsAdmin=$false },
    @{ Name='Edge GPU缓存';      Path="$HomeDir\AppData\Local\Microsoft\Edge\User Data\*\GPUCache";                      Level='safe'; NeedsAdmin=$false },
    @{ Name='Edge 媒体缓存';     Path="$HomeDir\AppData\Local\Microsoft\Edge\User Data\*\Media Cache";                   Level='safe'; NeedsAdmin=$false },
    @{ Name='Chrome缓存';        Path="$HomeDir\AppData\Local\Google\Chrome\User Data\*\Cache";                          Level='safe'; NeedsAdmin=$false },
    @{ Name='Chrome代码缓存';    Path="$HomeDir\AppData\Local\Google\Chrome\User Data\*\Code Cache";                     Level='safe'; NeedsAdmin=$false },
    @{ Name='Chrome ServiceWorker'; Path="$HomeDir\AppData\Local\Google\Chrome\User Data\*\Service Worker\CacheStorage"; Level='safe'; NeedsAdmin=$false },
    @{ Name='Chrome GPU缓存';    Path="$HomeDir\AppData\Local\Google\Chrome\User Data\*\GPUCache";                      Level='safe'; NeedsAdmin=$false },
    @{ Name='Chrome 媒体缓存';   Path="$HomeDir\AppData\Local\Google\Chrome\User Data\*\Media Cache";                   Level='safe'; NeedsAdmin=$false },
    # 编辑器 / Electron 应用
    @{ Name='VS Code缓存';       Path="$HomeDir\AppData\Roaming\Code\Cache";         Level='safe'; NeedsAdmin=$false },
    @{ Name='VS Code代码缓存';   Path="$HomeDir\AppData\Roaming\Code\Code Cache";    Level='safe'; NeedsAdmin=$false },
    @{ Name='VS Code数据缓存';   Path="$HomeDir\AppData\Roaming\Code\CachedData";    Level='safe'; NeedsAdmin=$false },
    @{ Name='VS Code GPU缓存';   Path="$HomeDir\AppData\Roaming\Code\GPUCache";      Level='safe'; NeedsAdmin=$false },
    @{ Name='VS Code日志';       Path="$HomeDir\AppData\Roaming\Code\logs";          Level='safe'; NeedsAdmin=$false },
    @{ Name='Discord缓存';       Path="$HomeDir\AppData\Roaming\discord\Cache";      Level='safe'; NeedsAdmin=$false },
    @{ Name='Discord代码缓存';   Path="$HomeDir\AppData\Roaming\discord\Code Cache"; Level='safe'; NeedsAdmin=$false },
    @{ Name='Slack缓存';         Path="$HomeDir\AppData\Roaming\Slack\Cache";        Level='safe'; NeedsAdmin=$false },
    @{ Name='Slack代码缓存';     Path="$HomeDir\AppData\Roaming\Slack\Code Cache";   Level='safe'; NeedsAdmin=$false },
    # 显卡着色器缓存
    @{ Name='NVIDIA DX着色器';   Path="$HomeDir\AppData\Local\NVIDIA\DXCache";       Level='safe'; NeedsAdmin=$false },
    @{ Name='NVIDIA GL着色器';   Path="$HomeDir\AppData\Local\NVIDIA\GLCache";       Level='safe'; NeedsAdmin=$false },
    @{ Name='NVIDIA通用缓存';    Path="$HomeDir\AppData\Local\NVIDIA Corporation\NV_Cache"; Level='safe'; NeedsAdmin=$false },
    # 只报告、不自动清理
    @{ Name='Windows Installer缓存'; Path='C:\Windows\Installer';                 Level='report'; NeedsAdmin=$true; Note='卸载/修复依赖, 手动删会导致软件无法卸载或修复; 仅报告, 需专业工具评估' }
)

$thumbExts = '.db','.tmp'   # 缩略图目录只清这两类，避免误伤

$rows = @()
foreach ($t in $targets) {
    $paths = @(Resolve-Path -Path $t.Path -EA SilentlyContinue)
    $size = 0; $count = 0
    $errs = @()
    if ($paths.Count -eq 0) {
        $status = if ($t.NeedsAdmin -and -not $isAdmin) { '受限·需管理员' } else { '不存在' }
    } else {
        foreach ($rp in $paths) {
            if ($t.Level -eq 'safe-thumb') {
                Get-ChildItem -LiteralPath $rp.Path -Force -File -EA SilentlyContinue -ErrorVariable +errs |
                    Where-Object { $_.Extension -in $thumbExts } | ForEach-Object { $size += $_.Length; $count++ }
            } else {
                Get-ChildItem -LiteralPath $rp.Path -Recurse -Force -File -EA SilentlyContinue -ErrorVariable +errs |
                    ForEach-Object { $size += $_.Length; $count++ }
            }
        }
        if (-not $isAdmin -and $t.NeedsAdmin) { $status = '受限·需管理员' }
        elseif ($errs.Count -gt 0) { $status = '部分无权限' }
        else { $status = '正常' }
    }
    $rows += [PSCustomObject]@{
        Name = $t.Name; Path = $t.Path; Level = $t.Level
        GB = [math]::Round($size/1GB, 3); Files = $count; Status = $status; Note = $t.Note
    }
}

# 其他用户账户的 Temp（多账户机器常是隐藏大头）
$otherUsers = @()
if (Test-Path 'C:\Users') {
    foreach ($u in (Get-ChildItem 'C:\Users' -Directory -Force -EA SilentlyContinue)) {
        if ($u.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        if ($u.FullName -ieq $HomeDir) { continue }
        $tp = Join-Path $u.FullName 'AppData\Local\Temp'
        if (Test-Path -LiteralPath $tp) { $otherUsers += $tp }
    }
}
if ($otherUsers.Count -gt 0) {
    $size = 0; $count = 0
    foreach ($tp in $otherUsers) {
        Get-ChildItem -LiteralPath $tp -Recurse -Force -File -EA SilentlyContinue |
            ForEach-Object { $size += $_.Length; $count++ }
    }
    $rows += [PSCustomObject]@{
        Name = "其他用户临时文件($($otherUsers.Count)个账户)"; Path = 'C:\Users\*\AppData\Local\Temp'; Level = 'safe'
        GB = [math]::Round($size/1GB, 3); Files = $count
        Status = if ($isAdmin) { '正常' } else { '受限·需管理员' }; Note = $null
    }
}

$rows = @($rows | Sort-Object GB -Descending)

[IO.File]::WriteAllText("$OutDir\junk-scan.json", ($rows | ConvertTo-Json -Depth 3), [Text.UTF8Encoding]::new($false))

$levelCn = @{ safe='可安全删除'; 'safe-thumb'='可安全删除(仅缓存文件)'; caution='谨慎删除'; recycle='清空前确认'; report='仅报告·不自动清理' }
function Get-SumGB([string[]]$levels) {
    $s = ($rows | Where-Object { $_.Level -in $levels } | Measure-Object GB -Sum).Sum
    if ($null -eq $s) { return 0 }
    return [math]::Round($s, 2)
}
$safeGB = Get-SumGB -levels @('safe','safe-thumb')
$recycleGB = Get-SumGB -levels @('recycle')
$cautionGB = Get-SumGB -levels @('caution')
$reportGB = Get-SumGB -levels @('report')
$restricted = @($rows | Where-Object { $_.Status -eq '受限·需管理员' -or $_.Status -eq '部分无权限' })

$rpt = New-Object System.Collections.Generic.List[string]
$rpt.Add("垃圾文件扫描报告  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $(if ($isAdmin) { '[管理员]' } else { '[普通权限]' })")
$rpt.Add("")
$rpt.Add(('{0,-24} {1,10} {2,8}  {3,-16} {4,-12} {5}' -f '项目','大小GB','文件数','建议','权限状态','路径'))
foreach ($r in $rows) {
    $rpt.Add(('{0,-26} {1,10} {2,8}  {3,-18} {4,-14} {5}' -f $r.Name, $r.GB, $r.Files, $levelCn[$r.Level], $r.Status, $r.Path))
}
$rpt.Add("")
$rpt.Add("合计: 可安全删除 $safeGB GB / 回收站 $recycleGB GB / 谨慎 $cautionGB GB / 仅报告 $reportGB GB")
if ($restricted.Count -gt 0) {
    $rpt.Add("")
    $rpt.Add("注意: $($restricted.Count) 项因权限未能完整统计（状态为「受限·需管理员」或「部分无权限」），其大小不代表真实值。")
    $rpt.Add("      需要真实数字时，用管理员 PowerShell 重跑本脚本（只读扫描，提权安全）。")
}
$rpt.Add("")
$rpt.Add("注意: hiberfil.sys/pagefile.sys/Windows.old 不在扫描范围, 如需处理请单独说明")
$rpt.Add("清理: 把确认项写入 junk-plan.json(removeDir/cleanDir, 路径支持通配符) 交 clean-executor 执行")
$rpt | Out-String | Out-File "$OutDir\junk-report.txt" -Encoding utf8
Write-Host "DONE -> $OutDir\junk-report.txt"
