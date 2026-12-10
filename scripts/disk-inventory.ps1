<#
.SYNOPSIS
  磁盘文件分布盘点（模块4 - 盘点阶段，只读）
.DESCRIPTION
  各固定盘容量、一级目录大小、用户目录与 AppData 明细，并输出「占用总账」：
  已用 = 可见（目录+根文件）+ 未归因（还原点/保留存储/NTFS 元数据/权限受限目录）。
  这是回答「C 盘满了但找不到大文件」的关键。
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File disk-inventory.ps1 -OutDir "$env:USERPROFILE\Desktop\cleanup-report"
  powershell -NoProfile -ExecutionPolicy Bypass -File disk-inventory.ps1 -Drives C:   # 只盘点 C 盘，更快
#>
param([string]$OutDir = "$env:USERPROFILE\Desktop\cleanup-report-$(Get-Date -Format 'yyyyMMdd')",
      [string]$HomeDir = $env:USERPROFILE,
      [string[]]$Drives = @())
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$script:sizeCache = @{}
function Get-DirStat($p) {
    # 用 robocopy 列目录(/L 只列不写)统计大小：原生枚举，比 Get-ChildItem 快数十倍；
    # /XJ 跳过 junction，避免重复计数与递归环。取不到统计时退回 .NET 枚举。结果按路径缓存。
    $key = $p.TrimEnd('\').ToLowerInvariant()
    if ($script:sizeCache.ContainsKey($key)) { return $script:sizeCache[$key] }
    $out = @(& robocopy.exe $p 'NULL' /L /S /XJ /BYTES /NFL /NDL /NP /NC /NS /NJH /R:0 /W:0 2>$null)
    $bytes = [int64]0; $files = 0; $ok = $false
    foreach ($line in $out) {
        if ($line -match '^\s*(?:Bytes?|字节(?:数)?)\s*[:：]\s*(\d+)') { $bytes = [int64]$Matches[1]; $ok = $true }
        elseif ($line -match '^\s*(?:Files?|文件(?:数)?)\s*[:：]\s*(\d+)') { $files = [int]$Matches[1] }
    }
    if (-not $ok) {
        try {
            foreach ($f in [IO.Directory]::EnumerateFiles($p, '*', [IO.SearchOption]::AllDirectories)) {
                try { $bytes += [IO.FileInfo]::new($f).Length; $files++ } catch { }
            }
        } catch { }
    }
    $st = [PSCustomObject]@{ GB = [math]::Round($bytes/1GB, 2); Files = $files; Bytes = $bytes }
    $script:sizeCache[$key] = $st
    return $st
}
function Get-RootFilesStat($p) {
    # 只统计目录第一层的散文件
    $bytes = [int64]0; $files = 0
    try {
        foreach ($f in [IO.Directory]::EnumerateFiles($p)) {
            try { $bytes += [IO.FileInfo]::new($f).Length; $files++ } catch { }
        }
    } catch { }
    return [PSCustomObject]@{ Bytes = $bytes; Files = $files }
}
function Get-SubDirsStat($p) {
    # 逐个子目录统计并缓存：子目录明细后续可直接命中，不必重复扫描
    $root = Get-RootFilesStat $p
    $bytes = $root.Bytes; $files = $root.Files
    try {
        foreach ($d in [IO.Directory]::EnumerateDirectories($p)) {
            try { if (([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint) { continue } } catch { continue }
            $st = Get-DirStat $d
            $bytes += $st.Bytes; $files += $st.Files
        }
    } catch { }
    $obj = [PSCustomObject]@{ GB = [math]::Round($bytes/1GB, 2); Files = $files; Bytes = $bytes }
    $script:sizeCache[$p.TrimEnd('\').ToLowerInvariant()] = $obj
    return $obj
}
function Get-ProfileStat($p) {
    # 用户目录：顶层子目录逐个统计；AppData 再拆 Local/Roaming/LocalLow，供后续明细复用
    $root = Get-RootFilesStat $p
    $bytes = $root.Bytes; $files = $root.Files
    try {
        foreach ($d in [IO.Directory]::EnumerateDirectories($p)) {
            try { if (([IO.File]::GetAttributes($d)) -band [IO.FileAttributes]::ReparsePoint) { continue } } catch { continue }
            if ($d.Name -ieq 'AppData') {
                $appRoot = Get-RootFilesStat $d.FullName
                $appBytes = $appRoot.Bytes; $appFiles = $appRoot.Files
                foreach ($sub in 'Local','Roaming','LocalLow') {
                    $sp = Join-Path $d.FullName $sub
                    if (Test-Path -LiteralPath $sp) {
                        $x = Get-SubDirsStat $sp
                        $appBytes += $x.Bytes; $appFiles += $x.Files
                    }
                }
                $appObj = [PSCustomObject]@{ GB = [math]::Round($appBytes/1GB, 2); Files = $appFiles; Bytes = $appBytes }
                $script:sizeCache[$d.FullName.ToLowerInvariant()] = $appObj
                $bytes += $appBytes; $files += $appFiles
            } else {
                $st = Get-DirStat $d
                $bytes += $st.Bytes; $files += $st.Files
            }
        }
    } catch { }
    $obj = [PSCustomObject]@{ GB = [math]::Round($bytes/1GB, 2); Files = $files; Bytes = $bytes }
    $script:sizeCache[$p.TrimEnd('\').ToLowerInvariant()] = $obj
    return $obj
}
function Test-Reparse($item) {
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}
function Get-FilesGB($files, $name) {
    $hit = @($files | Where-Object { $_.Name -ieq $name })
    if ($hit.Count -eq 0) { return 0 }
    $s = ($hit | Measure-Object Length -Sum).Sum
    if ($null -eq $s) { return 0 }
    return [math]::Round($s/1GB, 2)
}

# 系统级占用（全局）
$shadowGB = $null
try {
    $ss = Get-CimInstance -ClassName Win32_ShadowStorage -EA Stop
    if ($ss) { $shadowGB = [math]::Round((($ss | Measure-Object AllocatedSpace -Sum).Sum)/1GB, 2) }
} catch { $shadowGB = $null }

$reservedState = '未知'
$rm = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager' -EA SilentlyContinue
if ($rm -and $null -ne $rm.ShippedWithReserves) {
    $reservedState = if ($rm.ShippedWithReserves -eq 1) { '已启用' } else { '未启用' }
}

$vols = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Sort-Object DeviceID)
if ($Drives.Count -gt 0) { $vols = @($vols | Where-Object { $_.DeviceID -in $Drives }) }
$result = @()
$profiles = @()
foreach ($v in $vols) {
    Write-Host "盘点 $($v.DeviceID) ... (大目录可能耗时较久)"
    $root = $v.DeviceID + '\'
    $dirsAll = @()
    foreach ($d in (Get-ChildItem -LiteralPath $root -Directory -Force -EA SilentlyContinue)) {
        if (Test-Reparse $d) { continue }   # junction/符号链接跳过，避免重复计数
        if ($v.DeviceID -eq 'C:' -and $d.Name -ieq 'Users') {
            # 用户目录拆账户统计，明细缓存给后面的 Home/AppData 段落复用
            $usersBytes = [int64]0; $usersFiles = 0
            foreach ($u in (Get-ChildItem -LiteralPath $d.FullName -Directory -Force -EA SilentlyContinue)) {
                if (Test-Reparse $u) { continue }
                $ust = Get-ProfileStat $u.FullName
                $usersBytes += $ust.Bytes; $usersFiles += $ust.Files
                if ($ust.GB -gt 0.05) {
                    $profiles += [PSCustomObject]@{ Name = $u.Name; GB = $ust.GB; Files = $ust.Files; LastWrite = $u.LastWriteTime.ToString('yyyy-MM') }
                }
            }
            $usersRoot = Get-RootFilesStat $d.FullName
            $usersBytes += $usersRoot.Bytes; $usersFiles += $usersRoot.Files
            $dirsAll += [PSCustomObject]@{ Name = 'Users'; GB = [math]::Round($usersBytes/1GB, 2); Files = $usersFiles; LastWrite = $d.LastWriteTime.ToString('yyyy-MM') }
            continue
        }
        if ($d.Name -ieq 'Windows') { Write-Host "  扫描 Windows 目录（含 WinSxS，最慢的一步）..." }
        $st = Get-DirStat $d.FullName
        $dirsAll += [PSCustomObject]@{ Name = $d.Name; GB = $st.GB; Files = $st.Files; LastWrite = $d.LastWriteTime.ToString('yyyy-MM') }
    }

    $rootFiles = @(Get-ChildItem -LiteralPath $root -File -Force -EA SilentlyContinue)
    $rootSum = ($rootFiles | Measure-Object Length -Sum).Sum
    if ($null -eq $rootSum) { $rootSum = 0 }
    $dirsSum = ($dirsAll | Measure-Object GB -Sum).Sum
    if ($null -eq $dirsSum) { $dirsSum = 0 }
    $visibleGB = [math]::Round($dirsSum + ($rootSum/1GB), 2)
    $usedGB = [math]::Round(($v.Size - $v.FreeSpace)/1GB, 2)
    $hiddenGB = [math]::Round($usedGB - $visibleGB, 2)

    $dirsShow = @($dirsAll | Where-Object { $_.Name -notin 'System Volume Information','$Recycle.Bin','Recovery','Documents and Settings' } | Sort-Object GB -Descending)

    $result += [PSCustomObject]@{
        Drive = $v.DeviceID
        TotalGB = [math]::Round($v.Size/1GB, 0)
        FreeGB = [math]::Round($v.FreeSpace/1GB, 1)
        UsedGB = $usedGB
        VisibleGB = $visibleGB
        HiddenGB = $hiddenGB
        PageFileGB = Get-FilesGB $rootFiles 'pagefile.sys'
        HiberFileGB = Get-FilesGB $rootFiles 'hiberfil.sys'
        SwapFileGB = Get-FilesGB $rootFiles 'swapfile.sys'
        RootFilesGB = [math]::Round($rootSum/1GB, 2)
        Dirs = ($dirsAll | Sort-Object GB -Descending)
        ShowDirs = $dirsShow
    }
}

# 用户目录二级 + AppData 二级（膨胀源头）；命中上面缓存的直接取结果
$homeDirs = @(); $appdataDirs = @()
foreach ($d in (Get-ChildItem -LiteralPath $HomeDir -Directory -Force -EA SilentlyContinue)) {
    if (Test-Reparse $d) { continue }
    $st = Get-DirStat $d.FullName
    if ($st.GB -gt 0.05) { $homeDirs += [PSCustomObject]@{ Name = $d.Name; GB = $st.GB } }
}
foreach ($sub in 'Local','Roaming') {
    foreach ($d in (Get-ChildItem -LiteralPath "$HomeDir\AppData\$sub" -Directory -Force -EA SilentlyContinue)) {
        if (Test-Reparse $d) { continue }   # Application Data 等兼容性 junction 不能计入
        $st = Get-DirStat $d.FullName
        if ($st.GB -gt 0.3) { $appdataDirs += [PSCustomObject]@{ Zone = $sub; Name = $d.Name; GB = $st.GB; LastWrite = $d.LastWriteTime.ToString('yyyy-MM') } }
    }
}

$out = @{
    Volumes = $result
    Profiles = ($profiles | Sort-Object GB -Descending)
    HomeDirs = ($homeDirs | Sort-Object GB -Descending)
    AppDataDirs = ($appdataDirs | Sort-Object GB -Descending)
    SystemUsage = [PSCustomObject]@{
        ShadowCopyGB = $shadowGB
        ReservedStorage = $reservedState
        IsAdmin = $isAdmin
        Note = '未归因 = 已用 - 可见；WinSxS 已包含在 Windows 目录内（含硬链接，可能偏大）'
    }
}
[IO.File]::WriteAllText("$OutDir\disk-inventory.json", (ConvertTo-Json -InputObject $out -Depth 6), [Text.UTF8Encoding]::new($false))

$rpt = New-Object System.Collections.Generic.List[string]
$rpt.Add("磁盘分布盘点  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $(if ($isAdmin) { '[管理员]' } else { '[普通权限]' })")
foreach ($r in $result) {
    $rpt.Add("")
    $rpt.Add("===== $($r.Drive)  总 $([math]::Round($r.TotalGB,0))GB / 已用 $($r.UsedGB)GB / 剩余 $($r.FreeGB)GB =====")
    $rpt.Add(("[总账] 已用 {0} GB = 可见 {1} GB + 未归因 {2} GB" -f $r.UsedGB, $r.VisibleGB, $r.HiddenGB))
    if ($r.HiddenGB -lt 0) { $rpt.Add("  提示: 差值为负通常是硬链接/压缩导致可见值偏大，绝对值仅供参考") }
    $rpt.Add(("  根目录文件 {0} GB（pagefile {1} / hiberfil {2} / swapfile {3}）" -f $r.RootFilesGB, $r.PageFileGB, $r.HiberFileGB, $r.SwapFileGB))
    $rpt.Add("  未归因通常来自: 系统还原点、Windows 保留存储、NTFS 元数据、权限受限目录")
    $r.ShowDirs | ForEach-Object { $rpt.Add(('{0,10} GB  {1}  {2}' -f $_.GB, $_.LastWrite, $_.Name)) }
}
$rpt.Add("")
$rpt.Add("===== 系统级占用（全局） =====")
$rpt.Add("还原点/卷影副本已分配: $(if ($null -eq $shadowGB) { '未知（需管理员读取）' } else { "$shadowGB GB" })")
$rpt.Add("Windows 保留存储: $reservedState")
$rpt.Add("WinSxS 组件存储: 已包含在 Windows 目录大小内；明细需 DISM /Online /Cleanup-Image /AnalyzeComponentStore（管理员）")
$rpt.Add("")
$rpt.Add("===== 用户账户明细（C:\Users，>0.05GB） =====")
$profiles | Sort-Object GB -Descending | ForEach-Object { $rpt.Add(('{0,10} GB  {1}  {2}' -f $_.GB, $_.LastWrite, $_.Name)) }
$rpt.Add("")
$rpt.Add("===== 当前用户目录二级(>0.05GB) =====")
$homeDirs | Sort-Object GB -Descending | ForEach-Object { $rpt.Add(('{0,10} GB  {1}' -f $_.GB, $_.Name)) }
$rpt.Add("")
$rpt.Add("===== AppData 大户(>0.3GB) =====")
$appdataDirs | Sort-Object GB -Descending | ForEach-Object { $rpt.Add(('{0,10} GB  {1}\{2}  {3}' -f $_.GB, $_.Zone, $_.Name, $_.LastWrite)) }
$rpt | Out-String | Out-File "$OutDir\disk-inventory.txt" -Encoding utf8
Write-Host "DONE -> $OutDir\disk-inventory.txt"
