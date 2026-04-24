#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Defender 排除项一键配置
.DESCRIPTION
    给 Windows Defender 添加常用软件的进程和路径排除，
    减少实时扫描对 CPU 的占用。
#>

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "`n  Defender 排除项一键配置" -ForegroundColor Cyan
Write-Host "  $('─'*40)" -ForegroundColor DarkGray

# ============================================================
# 进程排除
# ============================================================

$processes = @(
    'warp.exe',
    'QQ.exe',
    'Weixin.exe',
    'WeChatApp.exe',
    'Obsidian.exe',
    'Snipaste.exe',
    'ManicTime.exe',
    'Doubao.exe',
    'YunShu.exe',
    'YunShuPlugin.exe',
    'ToDesk.exe',
    'msedge.exe',
    'chrome.exe',
    'Code.exe',
    'DSAService.exe',
    'svchost.exe'
)

Write-Host "`n  [进程排除]" -ForegroundColor Yellow

$current = (Get-MpPreference).ExclusionProcess
if (-not $current) { $current = @() }

foreach ($proc in $processes) {
    if ($current -contains $proc) {
        Write-Host "    [已有] $proc" -ForegroundColor DarkGray
    } else {
        Add-MpPreference -ExclusionProcess $proc
        Write-Host "    [添加] $proc" -ForegroundColor Green
    }
}

# ============================================================
# 路径排除
# ============================================================

$paths = @(
    "$env:LOCALAPPDATA\Temp",
    "$env:LOCALAPPDATA\Programs",
    "$env:APPDATA",
    "$env:LOCALAPPDATA\Microsoft\Edge",
    "$env:LOCALAPPDATA\Google\Chrome",
    "$env:LOCALAPPDATA\Programs\obsidian",
    "$env:LOCALAPPDATA\Programs\YunShu",
    "C:\Program Files\ToDesk",
    "C:\Program Files\Warp"
)

Write-Host "`n  [路径排除]" -ForegroundColor Yellow

$currentPaths = (Get-MpPreference).ExclusionPath
if (-not $currentPaths) { $currentPaths = @() }

foreach ($path in $paths) {
    if (Test-Path $path) {
        if ($currentPaths -contains $path) {
            Write-Host "    [已有] $path" -ForegroundColor DarkGray
        } else {
            Add-MpPreference -ExclusionPath $path
            Write-Host "    [添加] $path" -ForegroundColor Green
        }
    } else {
        Write-Host "    [跳过] $path (路径不存在)" -ForegroundColor DarkGray
    }
}

# ============================================================
# 结果确认
# ============================================================

Write-Host "`n  $('─'*40)" -ForegroundColor DarkGray
Write-Host "  当前排除列表:" -ForegroundColor Cyan

$prefs = Get-MpPreference
Write-Host "`n    进程排除:" -ForegroundColor Yellow
foreach ($p in $prefs.ExclusionProcess) {
    Write-Host "      - $p" -ForegroundColor White
}

Write-Host "`n    路径排除:" -ForegroundColor Yellow
foreach ($p in $prefs.ExclusionPath) {
    Write-Host "      - $p" -ForegroundColor White
}

Write-Host "`n  完成！跑一次 CpuIdleAnalyzer 看效果`n" -ForegroundColor Green
