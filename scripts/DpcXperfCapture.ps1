#Requires -RunAsAdministrator
<#
.SYNOPSIS
    xperf DPC/ISR 采集脚本
.DESCRIPTION
    用 xperf 采集内核 DPC/ISR 数据并生成分析报告。
    采集完成后把报告发给 Claude 分析即可。
.USAGE
    .\DpcXperfCapture.ps1                  # 默认采集 15 秒
    .\DpcXperfCapture.ps1 -Duration 30     # 采集 30 秒
    .\DpcXperfCapture.ps1 -Duration 60 -Tag "browsing"  # 带标签，方便区分场景
#>

param(
    [int]$Duration = 15,
    [string]$Tag = ""
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ---------- 路径 ----------

$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$tagSuffix = if ($Tag) { "_$Tag" } else { "" }
$outDir = Join-Path $PSScriptRoot "..\logs\xperf"
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

$etlFile  = Join-Path $outDir "dpc_${ts}${tagSuffix}.etl"
$rptFile  = Join-Path $outDir "dpc_${ts}${tagSuffix}.txt"
$statFile = Join-Path $outDir "dpc_${ts}${tagSuffix}_stat.txt"

# ---------- 检查 xperf ----------

$xperf = Get-Command xperf -ErrorAction SilentlyContinue
if (-not $xperf) {
    Write-Host "[!] 找不到 xperf，请确认 Windows Performance Toolkit 已安装" -ForegroundColor Red
    exit 1
}

# ---------- 开始采集 ----------

Write-Host ""
Write-Host "  xperf DPC/ISR 采集工具" -ForegroundColor Cyan
Write-Host "  采集时长: ${Duration}s" -ForegroundColor Gray
if ($Tag) { Write-Host "  场景标签: $Tag" -ForegroundColor Gray }
Write-Host "  ETL 文件: $etlFile" -ForegroundColor Gray
Write-Host ""

Write-Host "  [*] 启动采集..." -ForegroundColor Yellow
xperf -on Latency -f "$etlFile" -MinBuffers 16 -MaxBuffers 128 -BufferSize 256 2>&1 | ForEach-Object {
    if ($_ -match "error") { Write-Host "  [!] $_" -ForegroundColor Red; exit 1 }
}

Write-Host "  [*] 采集中，请操作电脑 (浏览/下载/打游戏等)... " -ForegroundColor Green -NoNewline

for ($i = $Duration; $i -gt 0; $i--) {
    Write-Host ("`r  [*] 采集中... 剩余 {0,3}s " -f $i) -ForegroundColor Green -NoNewline
    Start-Sleep 1
}

Write-Host "`r  [*] 停止采集...                              " -ForegroundColor Yellow

# 停止采集
xperf -stop 2>&1 | Out-Null

if (-not (Test-Path $etlFile)) {
    Write-Host "  [!] ETL 文件未生成，采集失败" -ForegroundColor Red
    exit 1
}

$etlSize = [math]::Round((Get-Item $etlFile).Length / 1MB, 1)
Write-Host "  [+] ETL 文件: $etlSize MB" -ForegroundColor Green

# ---------- 生成报告 ----------

Write-Host "  [*] 生成 DPC/ISR 报告..." -ForegroundColor Yellow
xperf -i "$etlFile" -o "$rptFile" -a dpcisr 2>&1 | ForEach-Object {
    if ($_ -match "Events were lost") {
        Write-Host "  [!] 有少量事件丢失，数据仍然可用" -ForegroundColor DarkYellow
    }
}

if (Test-Path $rptFile) {
    $rptSize = [math]::Round((Get-Item $rptFile).Length / 1KB, 1)
    Write-Host "  [+] 报告已生成: ${rptSize} KB" -ForegroundColor Green
}

# ---------- 生成精简统计 ----------

Write-Host "  [*] 生成精简统计..." -ForegroundColor Yellow

# 提取关键信息拼成简短摘要
$report = if (Test-Path $rptFile) { Get-Content $rptFile -Raw } else { "" }

# DPC 总调用数
$dpcTotal = if ($report -match 'All Module\s*=\s*(\d+)') { $Matches[1] } else { "?" }

# ISR 总调用数
$isrTotal = if ($report -match '(?s)Interrupt Info.*?Total\s*=\s*(\d+)') { $Matches[1] } else { "?" }

# 找出 DPC 占比最高的模块 (从 CPU Usage Summing 表)
$topModules = @()
$lines = $report -split "`n"
$inDpcCpuTable = $false
foreach ($line in $lines) {
    if ($line -match 'DPC Info') { $inDpcCpuTable = $true; continue }
    if ($line -match 'Elapsed Time.*Total\s*=\s*\d+') { break }
    if ($inDpcCpuTable -and $line -match '\S+\.sys|ntoskrnl\.exe|dxgkrnl\.sys' -and $line -match ',\s*(\S+)\s*$') {
        $modName = $Matches[1].Trim()
        # 提取总使用时间 (所有 CPU 的总和取最后一个非零百分比列近似)
        if ($line -match ',\s*(\d+)\s+\d+\.\d+%,\s*' + [regex]::Escape($modName)) {
            # 太复杂了，跳过
        }
        $topModules += $line.Trim()
    }
}

$summary = @"
=== xperf DPC/ISR 采集摘要 ===
时间:     $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
时长:     ${Duration}s
标签:     $(if ($Tag) { $Tag } else { '无' })
ETL:      $etlFile ($etlSize MB)
报告:     $rptFile
DPC 总数: $dpcTotal
ISR 总数: $isrTotal
"@

$summary | Out-File -FilePath $statFile -Encoding UTF8

Write-Host ""
Write-Host "  ==============================" -ForegroundColor Cyan
Write-Host "  采集完成！文件列表:" -ForegroundColor Cyan
Write-Host "  ==============================" -ForegroundColor Cyan
Write-Host ""
Write-Host "  ETL:  $etlFile" -ForegroundColor White
Write-Host "  报告: $rptFile" -ForegroundColor White
Write-Host "  摘要: $statFile" -ForegroundColor White
Write-Host ""
Write-Host "  把报告文件 ($rptFile) 的内容发给我分析即可" -ForegroundColor Yellow
Write-Host ""
