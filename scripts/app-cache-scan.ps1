<#
.SYNOPSIS
  应用缓存扫描（模块3补充 - 只读，仅报告）
.DESCRIPTION
  扫描微信/企业微信/QQ/钉钉/飞书/Teams/OneDrive/iPhone 备份/Steam 等应用的数据与缓存体积。
  本脚本只报大小，绝不出清理计划：这些目录多含聊天记录、接收文件、账号数据，删错不可恢复。
  需要清理时由用户手动退出应用后，按提示处理缓存子目录或使用应用内清理功能。
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File app-cache-scan.ps1 -OutDir "$env:USERPROFILE\Desktop\cleanup-report"
#>
param(
    [string]$OutDir = "$env:USERPROFILE\Desktop\cleanup-report-$(Get-Date -Format 'yyyyMMdd')",
    [string]$HomeDir = $env:USERPROFILE,
    [switch]$IncludeOtherUsers
)
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

function Measure-Target([string]$p) {
    $paths = @(Resolve-Path -Path $p -EA SilentlyContinue | ForEach-Object { $_.Path })
    if ($paths.Count -eq 0) { return $null }
    $size = [int64]0; $count = 0
    foreach ($rp in $paths) {
        Get-ChildItem -LiteralPath $rp -Recurse -Force -File -EA SilentlyContinue |
            ForEach-Object { $size += $_.Length; $count++ }
    }
    return [PSCustomObject]@{ GB = [math]::Round($size / 1GB, 3); Files = $count }
}

function Measure-Paths([string[]]$paths) {
    $size = [int64]0; $count = 0; $denied = $false
    foreach ($p in $paths) {
        foreach ($r in @(Resolve-Path -Path $p -EA SilentlyContinue | ForEach-Object { $_.Path })) {
            $errs = @()
            Get-ChildItem -LiteralPath $r -Recurse -Force -File -EA SilentlyContinue -ErrorVariable +errs |
                ForEach-Object { $size += $_.Length; $count++ }
            if ($errs.Count -gt 0) { $denied = $true }
        }
    }
    return [PSCustomObject]@{ GB = [math]::Round($size / 1GB, 3); Files = $count; Denied = $denied }
}

# Steam 安装目录（注册表优先）
$steamRoot = $null
try {
    $sp = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -Name SteamPath -EA Stop).SteamPath
    if ($sp) { $steamRoot = $sp -replace '/', '\' }
} catch { }
if (-not $steamRoot) {
    foreach ($guess in @("${env:ProgramFiles(x86)}\Steam", "$env:ProgramFiles\Steam")) {
        if (Test-Path -LiteralPath $guess) { $steamRoot = $guess; break }
    }
}

$targets = @(
    @{ Name = '微信数据目录(旧版)'; Path = "$HomeDir\Documents\WeChat Files"; Level = 'report'; Note = '聊天记录与接收文件，属用户数据；只建议在微信内清理缓存' },
    @{ Name = '微信数据目录(4.x)'; Path = "$HomeDir\Documents\xwechat_files"; Level = 'report'; Note = '聊天记录与接收文件，属用户数据；只建议在微信内清理缓存' },
    @{ Name = '微信文件缓存'; Path = "$HomeDir\Documents\WeChat Files\*\FileStorage\Cache"; Level = 'confirm'; Note = '退出微信后可删，会重新下载；不含聊天记录' },
    @{ Name = '微信视频缓存'; Path = "$HomeDir\Documents\WeChat Files\*\FileStorage\Video"; Level = 'report'; Note = '可能是用户保存的视频，需人工确认' },
    @{ Name = '企业微信数据'; Path = "$HomeDir\Documents\WXWork"; Level = 'report'; Note = '含聊天文件与缓存；优先用企业微信内清理' },
    @{ Name = 'QQ数据目录'; Path = "$HomeDir\Documents\Tencent Files"; Level = 'report'; Note = '聊天记录、图片与文件，属用户数据' },
    @{ Name = '钉钉数据目录'; Path = "$HomeDir\AppData\Roaming\DingTalk"; Level = 'confirm'; Note = '含账号数据与缓存；退出钉钉后可清理缓存子目录' },
    @{ Name = '飞书数据目录'; Path = "$HomeDir\AppData\Roaming\Lark"; Level = 'confirm'; Note = '含账号数据与缓存；退出飞书后可清理缓存子目录' },
    @{ Name = '飞书本地缓存'; Path = "$HomeDir\AppData\Local\Lark"; Level = 'confirm'; Note = '退出飞书后可清理，会重新下载' },
    @{ Name = '新版 Teams 缓存'; Path = "$HomeDir\AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams"; Level = 'confirm'; Note = '退出 Teams 后可清理缓存，会重新同步' },
    @{ Name = '经典 Teams 缓存'; Path = "$HomeDir\AppData\Roaming\Microsoft\Teams"; Level = 'confirm'; Note = '退出 Teams 后可清理缓存，会重新同步' },
    @{ Name = 'OneDrive 缓存'; Path = "$HomeDir\AppData\Local\Microsoft\OneDrive"; Level = 'report'; Note = '不建议直接删；在 OneDrive 设置中管理同步与释放空间' },
    @{ Name = 'iPhone 备份'; Path = "$HomeDir\AppData\Roaming\Apple Computer\MobileSync\Backup"; Level = 'report'; Note = '整机备份，可能很大；在 iTunes/访达中删除旧备份' }
)
if ($steamRoot) {
    $targets += @{ Name = 'Steam 着色器缓存'; Path = "$steamRoot\steamapps\shadercache"; Level = 'confirm'; Note = '退出 Steam 后可删，游戏会重新编译着色器' }
    $targets += @{ Name = 'Steam 下载缓存'; Path = "$steamRoot\steamapps\downloading"; Level = 'confirm'; Note = '未完成下载的临时数据，退出 Steam 后可删' }
    $targets += @{ Name = 'Steam 应用缓存'; Path = "$steamRoot\appcache"; Level = 'confirm'; Note = '退出 Steam 后可删，会重新生成' }
    $targets += @{ Name = 'Steam 清单缓存'; Path = "$steamRoot\depotcache"; Level = 'confirm'; Note = '退出 Steam 后可删，会重新下载清单' }
}

$rows = @()
foreach ($t in $targets) {
    $m = Measure-Target $t.Path
    if ($null -eq $m) { continue }
    $rows += [PSCustomObject]@{
        Name = $t.Name; Path = $t.Path; Level = $t.Level
        GB = $m.GB; Files = $m.Files; Note = $t.Note
    }
}
# 其他用户账户（多用户机器常是隐藏大头；需管理员权限，受限时标注）
if ($IncludeOtherUsers -and (Test-Path 'C:\Users')) {
    $me = Split-Path -Leaf $HomeDir
    foreach ($u in (Get-ChildItem 'C:\Users' -Directory -Force -EA SilentlyContinue)) {
        if ($u.Name -ieq $me) { continue }
        if ($u.Name -in @('Public', 'Default', 'Default User', 'All Users')) { continue }
        if ($u.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $paths = @(
            "$($u.FullName)\Documents\WeChat Files",
            "$($u.FullName)\Documents\xwechat_files",
            "$($u.FullName)\Documents\Tencent Files",
            "$($u.FullName)\Documents\WXWork",
            "$($u.FullName)\AppData\Roaming\DingTalk",
            "$($u.FullName)\AppData\Roaming\Lark",
            "$($u.FullName)\AppData\Roaming\Microsoft\Teams"
        )
        $m = Measure-Paths $paths
        if ($m.GB -eq 0 -and -not $m.Denied) { continue }
        $note = if ($m.Denied) { '部分目录无权限，数字偏小；请用管理员重跑' } else { '含聊天记录/接收文件，仅报告' }
        $rows += [PSCustomObject]@{
            Name = "其他账户 $($u.Name) 应用数据"; Path = "$($u.FullName)\Documents, AppData\Roaming"; Level = 'report'
            GB = $m.GB; Files = $m.Files; Note = $note
        }
    }
}

$rows = @($rows | Sort-Object GB -Descending)

[IO.File]::WriteAllText("$OutDir\app-cache.json", ($rows | ConvertTo-Json -Depth 3), [Text.UTF8Encoding]::new($false))

$levelCn = @{ confirm = '确认后可删(会重建/重下)'; report = '仅报告·不建议脚本删' }
$rpt = New-Object System.Collections.Generic.List[string]
$rpt.Add("应用缓存扫描报告  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$rpt.Add('说明: 本清单只报大小，不进入清理计划；这些目录多含聊天记录/账号数据，删错不可恢复。')
$rpt.Add('')
$rpt.Add(('{0,-24} {1,10} {2,8}  {3,-22} {4}' -f '项目', '大小GB', '文件数', '建议', '路径'))
foreach ($r in $rows) {
    $rpt.Add(('{0,-26} {1,10} {2,8}  {3,-24} {4}' -f $r.Name, $r.GB, $r.Files, $levelCn[$r.Level], $r.Path))
    if ($r.Note) { $rpt.Add(('  → {0}' -f $r.Note)) }
}
$sumGB = ($rows | Measure-Object GB -Sum).Sum
if ($null -eq $sumGB) { $sumGB = 0 }
$totalGB = [math]::Round($sumGB, 2)
$rpt.Add('')
$rpt.Add("合计: $totalGB GB（仅供参考，不代表可直接删除）")
$rpt.Add('')
$rpt.Add('建议: 先关闭对应软件，再按“建议”列处理；拿不准就保留，或在软件内使用自带的清理/存储管理功能。')
$rpt | Out-String | Out-File "$OutDir\app-cache-report.txt" -Encoding utf8
Write-Host "DONE -> $OutDir\app-cache-report.txt"
