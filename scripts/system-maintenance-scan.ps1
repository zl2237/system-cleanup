<#
.SYNOPSIS
  系统维护项扫描（模块3补充 - 只读不删）
.DESCRIPTION
  只读扫描 WinSxS 组件存储、系统还原点/卷影副本、Windows 保留存储、
  hiberfil.sys / pagefile.sys / swapfile.sys / Windows.old 的大小与状态。
  不删除、不修改任何设置；DISM 分析需要管理员，普通权限下标记为「受限·需管理员」。
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File system-maintenance-scan.ps1 -OutDir "$env:USERPROFILE\Desktop\cleanup-report"
#>
param(
    [string]$OutDir = "$env:USERPROFILE\Desktop\cleanup-report-$(Get-Date -Format 'yyyyMMdd')",
    [int]$DismTimeoutSec = 300,
    [switch]$SkipWinSxS
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$restricted = New-Object System.Collections.Generic.List[string]

function Measure-PathGB([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $s = [int64]0
    Get-ChildItem -LiteralPath $p -Recurse -Force -File -EA SilentlyContinue | ForEach-Object { $s += $_.Length }
    return [math]::Round($s / 1GB, 2)
}
function Get-SpecialFile([string]$p) {
    # pagefile/hiberfil/swapfile 无法用 Test-Path/Get-Item 直接访问，只能从父目录列举
    $dir = Split-Path -Parent $p
    $leaf = Split-Path -Leaf $p
    if (-not (Test-Path -LiteralPath $dir)) { return $null }
    return Get-ChildItem -LiteralPath $dir -Force -File -EA SilentlyContinue |
        Where-Object { $_.Name -ieq $leaf } | Select-Object -First 1
}
function Convert-SizeToGB([string]$num, [string]$unit) {
    $v = [double]($num -replace ',', '.')
    if ($unit -ieq 'MB') { return [math]::Round($v / 1024, 2) }
    return [math]::Round($v, 2)
}

# 1) WinSxS 组件存储（DISM 分析，需要管理员）
$winSxS = [ordered]@{ status = ''; actualGB = $null; reclaimableGB = $null; recommended = $null }
if ($SkipWinSxS) {
    $winSxS.status = '已跳过（-SkipWinSxS）'
} elseif (-not $isAdmin) {
    $winSxS.status = '受限·需管理员'
    $restricted.Add('WinSxS 组件存储分析（DISM 需管理员）')
} else {
    $dismOut = Join-Path $OutDir '_dism-analyze.out.txt'
    $dismErr = Join-Path $OutDir '_dism-analyze.err.txt'
    try {
        $proc = Start-Process -FilePath "$env:SystemRoot\System32\dism.exe" `
            -ArgumentList @('/Online', '/Cleanup-Image', '/AnalyzeComponentStore') `
            -RedirectStandardOutput $dismOut -RedirectStandardError $dismErr -PassThru -NoNewWindow
        $finished = $proc.WaitForExit([int]($DismTimeoutSec * 1000))
        if (-not $finished) {
            try { $proc.Kill() } catch { }
            try { [void]$proc.WaitForExit(5000) } catch { }
            $winSxS.status = "分析超时（>{0}s）·请手动运行 dism /Online /Cleanup-Image /AnalyzeComponentStore" -f $DismTimeoutSec
            $restricted.Add('WinSxS 组件存储分析超时')
        } else {
            $raw = @(Get-Content -LiteralPath $dismOut -Encoding Default -EA SilentlyContinue)
            $numLines = @($raw | Where-Object { $_ -match '(\d+(?:[.,]\d+)?)\s*(GB|MB)' })
            if ($numLines.Count -ge 1) {
                # DISM 输出顺序固定：第 1 个数字是「实际大小」，第 5 个是「可回收空间」
                $m = [regex]::Match($numLines[0], '(\d+(?:[.,]\d+)?)\s*(GB|MB)')
                $winSxS.actualGB = Convert-SizeToGB $m.Groups[1].Value $m.Groups[2].Value
                if ($numLines.Count -ge 5) {
                    $m2 = [regex]::Match($numLines[4], '(\d+(?:[.,]\d+)?)\s*(GB|MB)')
                    $winSxS.reclaimableGB = Convert-SizeToGB $m2.Groups[1].Value $m2.Groups[2].Value
                } else {
                    $winSxS.reclaimableGB = 0
                }
                $recLine = @($raw | Where-Object { $_ -match '(Recommended|建议)' })
                if ($recLine.Count -gt 0 -and $recLine[0] -match '(Yes|True|是)') { $winSxS.recommended = $true }
                elseif ($recLine.Count -gt 0) { $winSxS.recommended = $false }
                $winSxS.status = '正常'
            } else {
                $winSxS.status = "解析失败（DISM 退出码 $($proc.ExitCode)）·请手动运行 DISM AnalyzeComponentStore"
            }
        }
    } catch {
        $winSxS.status = '分析失败·请手动运行 DISM AnalyzeComponentStore'
        $restricted.Add("WinSxS 组件存储分析失败: $($_.Exception.Message)")
    } finally {
        Remove-Item -LiteralPath $dismOut, $dismErr -Force -EA SilentlyContinue
    }
}

# 2) 系统还原点 / 卷影副本
$shadowStorage = @()
$shadowCopies = @()
$volMap = @{}
Get-CimInstance -ClassName Win32_Volume -EA SilentlyContinue | ForEach-Object {
    if ($_.DeviceID) { $volMap[$_.DeviceID] = $_.DriveLetter }
}
try {
    $shadowStorage = @(Get-CimInstance -ClassName Win32_ShadowStorage -EA Stop | ForEach-Object {
        $vid = $null
        try { $vid = $_.Volume.DeviceID } catch { }
        $label = if ($vid) { if ($volMap[$vid]) { "$($volMap[$vid]) ($vid)" } else { $vid } } else { '未知卷' }
        [PSCustomObject]@{
            volume      = $label
            allocatedGB = [math]::Round([double]$_.AllocatedSpace / 1GB, 2)
            usedGB      = [math]::Round([double]$_.UsedSpace / 1GB, 2)
            maxGB       = [math]::Round([double]$_.MaxSpace / 1GB, 2)
        }
    })
} catch {
    $restricted.Add('系统还原点占用（Win32_ShadowStorage 查询失败）')
}
try {
    $shadowCopies = @(Get-CimInstance -ClassName Win32_ShadowCopy -EA Stop | Sort-Object InstallDate | ForEach-Object {
        $dt = $null
        try { $dt = [Management.ManagementDateTimeConverter]::ToDateTime($_.InstallDate).ToString('yyyy-MM-dd HH:mm') } catch { }
        if ([string]::IsNullOrWhiteSpace($dt)) { $dt = '时间未知' }
        $vid = $null
        try { $vid = $_.VolumeName } catch { }
        [PSCustomObject]@{ id = $_.ID; volume = $vid; installDate = $dt }
    })
} catch {
    if ($isAdmin) { $restricted.Add('卷影副本列表（查询失败）') }
}

# 3) Windows 保留存储（DISM，需要管理员）
$resState = '未知'
if (-not $isAdmin) {
    $restricted.Add('Windows 保留存储状态（DISM 需管理员）')
} else {
    $rf = Join-Path $OutDir '_dism-reserved.txt'
    cmd.exe /c "dism.exe /Online /Get-ReservedStorageState > `"$rf`" 2>&1" | Out-Null
    if (Test-Path -LiteralPath $rf) {
        $rl = @(Get-Content -LiteralPath $rf -Encoding Default -EA SilentlyContinue)
        Remove-Item -LiteralPath $rf -Force -EA SilentlyContinue
        if (@($rl | Where-Object { $_ -match 'Disabled|已禁用' }).Count -gt 0) { $resState = '已禁用' }
        elseif (@($rl | Where-Object { $_ -match 'Enabled|已启用' }).Count -gt 0) { $resState = '已启用' }
    }
}

# 4) hiberfil / pagefile / swapfile / Windows.old
$files = @()
foreach ($item in @(
    @{ Name = 'hiberfil.sys'; Path = 'C:\hiberfil.sys'; Kind = 'file' },
    @{ Name = 'pagefile.sys'; Path = 'C:\pagefile.sys'; Kind = 'file' },
    @{ Name = 'swapfile.sys'; Path = 'C:\swapfile.sys'; Kind = 'file' },
    @{ Name = 'Windows.old'; Path = 'C:\Windows.old'; Kind = 'dir' }
)) {
    if ($item.Kind -eq 'file') {
        $entry = Get-SpecialFile $item.Path
        $gb = if ($entry) { [math]::Round($entry.Length / 1GB, 2) } else { $null }
        $exists = ($null -ne $entry)
    } else {
        $exists = Test-Path -LiteralPath $item.Path
        $gb = if ($exists) { Measure-PathGB $item.Path } else { $null }
    }
    $files += [PSCustomObject]@{ name = $item.Name; path = $item.Path; exists = $exists; GB = $gb }
}

$pageFileSettings = @()
try {
    $pageFileSettings = @(Get-CimInstance -ClassName Win32_PageFileSetting -EA SilentlyContinue | ForEach-Object {
        [PSCustomObject]@{ name = $_.Name; initialMB = $_.InitialSize; maximumMB = $_.MaximumSize }
    })
} catch { }

$report = [ordered]@{
    generatedAt     = (Get-Date -Format 's')
    isAdmin         = $isAdmin
    winSxS          = $winSxS
    shadowStorage   = @($shadowStorage)
    shadowCopies    = @($shadowCopies)
    reservedStorage = [ordered]@{ state = $resState }
    systemFiles     = @($files)
    pageFileSettings = @($pageFileSettings)
    restricted      = @($restricted)
}
[IO.File]::WriteAllText("$OutDir\system-maintenance.json", ($report | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))

# 文本报告
$rpt = New-Object System.Collections.Generic.List[string]
$rpt.Add("系统维护项扫描报告  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $(if ($isAdmin) { '[管理员]' } else { '[普通权限]' })")
$rpt.Add('')
$rpt.Add('[WinSxS 组件存储]')
if ($winSxS.status -eq '正常') {
    $rpt.Add(("  实际大小: {0} GB   可回收空间: {1} GB   建议清理: {2}" -f $winSxS.actualGB, $winSxS.reclaimableGB, $(if ($winSxS.recommended) { '是' } else { '否/未知' })))
} else {
    $rpt.Add("  状态: $($winSxS.status)")
}
$rpt.Add('')
$rpt.Add('[系统还原点 / 卷影副本]')
if ($shadowStorage.Count -gt 0) {
    foreach ($s in $shadowStorage) {
        $rpt.Add(("  卷 {0}: 已分配 {1} GB / 已用 {2} GB / 上限 {3} GB" -f $s.volume, $s.allocatedGB, $s.usedGB, $s.maxGB))
    }
} else {
    $rpt.Add('  未发现还原点占用（或查询受限）')
}
$rpt.Add("  卷影副本数量: $($shadowCopies.Count)")
foreach ($c in ($shadowCopies | Select-Object -Last 5)) {
    $rpt.Add(("    - {0}  {1}" -f $c.installDate, $c.volume))
}
$rpt.Add('')
$rpt.Add('[Windows 保留存储]')
$rpt.Add("  状态: $resState")
$rpt.Add('')
$rpt.Add('[系统文件与目录]')
foreach ($f in $files) {
    if ($f.exists -and $null -ne $f.GB) { $rpt.Add(("  {0,-16} {1,8} GB   {2}" -f $f.name, $f.GB, $f.path)) }
    elseif ($f.exists) { $rpt.Add(("  {0,-16} {1,8}      {2}" -f $f.name, '存在·大小不可读', $f.path)) }
    else { $rpt.Add(("  {0,-16} {1,8}      {2}" -f $f.name, '不存在', $f.path)) }
}
if ($pageFileSettings.Count -gt 0) {
    $rpt.Add('  虚拟内存设置:')
    foreach ($p in $pageFileSettings) {
        $rpt.Add(("    - {0}  初始 {1} MB / 最大 {2} MB" -f $p.name, $p.initialMB, $p.maximumMB))
    }
} else {
    $rpt.Add('  虚拟内存设置: 系统托管或未查询到')
}
if ($restricted.Count -gt 0) {
    $rpt.Add('')
    $rpt.Add("注意: $($restricted.Count) 项未能完整统计（需管理员）:")
    foreach ($r in $restricted) { $rpt.Add("  - $r") }
    $rpt.Add('  用管理员 PowerShell 重跑本脚本可获取真实数字（只读扫描，提权安全）。')
}
$rpt.Add('')
$rpt.Add('可选清理动作（都需用户确认，写进 PlanFile 交 clean-executor）:')
$rpt.Add('  - dismCleanup              : DISM StartComponentCleanup 清理 WinSxS（ResetBase 可选，清理后不可卸载已装更新）')
$rpt.Add('  - deleteShadowCopies       : 删除全部卷影副本（all=true）或最旧 N 个（deleteOldest=N）')
$rpt.Add('  - disableReservedStorage   : 关闭 Windows 保留存储（DISM Set-ReservedStorageState）')
$rpt.Add('  - disableHibernate         : 关闭休眠并删除 hiberfil.sys（powercfg /h off，约等于内存大小）')
$rpt.Add('  - pagefile / Windows.old   : 仅给系统设置指引，脚本不自动改')
$rpt | Out-String | Out-File "$OutDir\system-maintenance-report.txt" -Encoding utf8
Write-Host "DONE -> $OutDir\system-maintenance-report.txt"
