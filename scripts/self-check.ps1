<#
.SYNOPSIS
  脚本自检（语法 + 关键系统路径 + UTF-8 BOM）
.DESCRIPTION
  遍历 scripts 下的 .ps1：
  1. 用 PowerShell 解析器检查语法错误（致命）
  2. 提取脚本中的盘符字面量，检查关键系统路径是否拼错（致命）
  3. 检查 .ps1 是否为 UTF-8 带 BOM（PS 5.1 否则中文乱码，-Strict 时致命）
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File self-check.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File self-check.ps1 -Strict
#>
param(
    [string]$ScriptsDir = $PSScriptRoot,
    [switch]$Strict
)
$ErrorActionPreference = 'Stop'

$files = @(Get-ChildItem -LiteralPath $ScriptsDir -Filter '*.ps1' -File | Sort-Object Name)
$syntaxErrors = New-Object System.Collections.Generic.List[string]
$bomWarnings = New-Object System.Collections.Generic.List[string]
$literalMap = @{}

$rx = [regex]'[''"]([A-Za-z]:\\[^''"\r\n]+)[''"]'
$validatePrefix = @('C:\Windows', 'C:\ProgramData', 'C:\Program Files')
$expectedAbsent = @(
    'C:\Windows.old', 'C:\Windows\MEMORY.DMP', 'C:\Windows\Minidump',
    'C:\Windows\LiveKernelReports'
)

foreach ($f in $files) {
    # UTF-8 BOM
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    if ($bytes.Length -lt 3 -or $bytes[0] -ne 0xEF -or $bytes[1] -ne 0xBB -or $bytes[2] -ne 0xBF) {
        $bomWarnings.Add($f.Name)
    }
    # 语法
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    foreach ($e in $errs) {
        $syntaxErrors.Add(("{0}:{1}  {2}" -f $f.Name, $e.Extent.StartLineNumber, $e.Message))
    }
    # 路径字面量
    $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    foreach ($m in $rx.Matches($text)) {
        $lit = $m.Groups[1].Value
        if ($lit -match '\$') { continue }          # 含变量的动态路径
        if ($lit -match '[\\]{2}') { continue }     # JSON/文档里的转义路径
        if ($lit -match '[*?]') { continue }        # 通配符路径
        $literalMap[$lit] = $f.Name
    }
}

$missingCritical = New-Object System.Collections.Generic.List[string]
$missingOther = New-Object System.Collections.Generic.List[string]
foreach ($lit in $literalMap.Keys) {
    $isValidated = $false
    foreach ($p in $validatePrefix) { if ($lit.StartsWith($p, [StringComparison]::OrdinalIgnoreCase)) { $isValidated = $true; break } }
    if (-not $isValidated) { continue }
    if (Test-Path -LiteralPath $lit) { continue }
    if ($expectedAbsent -contains $lit) { continue }
    $missingOther.Add(("{0}  ({1})" -f $lit, $literalMap[$lit]))
}
foreach ($p in @('C:\Windows', 'C:\Windows\Temp', 'C:\Windows\SoftwareDistribution\Download', 'C:\ProgramData', 'C:\Users')) {
    if (-not (Test-Path -LiteralPath $p)) { $missingCritical.Add($p) }
}

Write-Host ("自检: {0} 个脚本" -f $files.Count)
if ($syntaxErrors.Count -gt 0) {
    Write-Host ("[失败] 语法错误 {0} 处:" -f $syntaxErrors.Count) -ForegroundColor Red
    $syntaxErrors | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
} else {
    Write-Host '[通过] 语法检查' -ForegroundColor Green
}
if ($bomWarnings.Count -gt 0) {
    Write-Host ("[警告] 缺少 UTF-8 BOM: {0}" -f ($bomWarnings -join ', ')) -ForegroundColor Yellow
} else {
    Write-Host '[通过] UTF-8 BOM' -ForegroundColor Green
}
if ($missingCritical.Count -gt 0) {
    Write-Host ("[失败] 关键系统路径缺失: {0}" -f ($missingCritical -join ', ')) -ForegroundColor Red
} else {
    Write-Host '[通过] 关键系统路径' -ForegroundColor Green
}
if ($missingOther.Count -gt 0) {
    Write-Host ("[提示] {0} 个系统路径当前不存在（多为可选/未生成的缓存位置）:" -f $missingOther.Count) -ForegroundColor DarkGray
    $missingOther | Sort-Object | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
}

$failed = ($syntaxErrors.Count -gt 0) -or ($missingCritical.Count -gt 0)
if ($Strict -and ($bomWarnings.Count -gt 0)) { $failed = $true }
if ($failed) { exit 1 }
Write-Host '[完成] 自检通过' -ForegroundColor Green
exit 0
