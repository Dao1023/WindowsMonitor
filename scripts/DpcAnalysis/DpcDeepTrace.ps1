#Requires -RunAsAdministrator
<#
.SYNOPSIS
    网络栈深层瓶颈分析 - 定位 DPC 卡在哪一层
.DESCRIPTION
    使用多种 xperf 分析模式，精确定位：
    - DPC 具体卡在哪个驱动的哪个函数
    - 哪个进程导致的网络 DPC 最多
    - DPC 队列深度和排队时间
    - 网络栈各层延迟分布
.USAGE
    .\DpcDeepTrace.ps1
    .\DpcDeepTrace.ps1 -Duration 20
#>

param(
    [int]$Duration = 15
)

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $PSScriptRoot "..\logs\xperf"
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

$base = "deep_${ts}"
$etlFile = Join-Path $outDir "${base}.etl"

Write-Host ""
Write-Host "  网络栈深层瓶颈分析" -ForegroundColor Cyan
Write-Host "  采集时长: ${Duration}s" -ForegroundColor Gray
Write-Host ""

# ============================================================
# Phase 1: 采集 - 使用更丰富的 provider 组合
# ============================================================

Write-Host "  [*] Phase 1: 启动深度采集..." -ForegroundColor Yellow
Write-Host "      包含: DPC/ISR + CPU 采样 + 网络栈 ETW + 进程追踪" -ForegroundColor Gray

# Latency = PROC_THREAD + LOADER + INTERRUPT + DPC + PROFILE (含 CPU 采样)
xperf -on Latency -f "$etlFile" `
    -MinBuffers 32 -MaxBuffers 256 -BufferSize 256 2>&1 | ForEach-Object {
    if ($_ -match "error") { Write-Host "  [!] $_" -ForegroundColor Red }
}

# 单独启动网络栈 user-mode provider 追踪
xperf -start NetTrace -on "Microsoft-Windows-TCPIP+Microsoft-Windows-NDIS+Microsoft-Windows-WFP+Microsoft-Windows-Kernel-Network" `
    -f (Join-Path $outDir "${base}_net.etl") `
    -MinBuffers 16 -MaxBuffers 128 -BufferSize 256 2>$null

Write-Host "  [*] 采集中..." -ForegroundColor Green
for ($i = $Duration; $i -gt 0; $i--) {
    Write-Host ("`r  [*] 采集中... 剩余 {0,3}s  " -f $i) -ForegroundColor Green -NoNewline
    Start-Sleep 1
}
Write-Host "`r  [*] 停止采集...                    " -ForegroundColor Yellow
xperf -stop 2>&1 | Out-Null
xperf -stop NetTrace 2>$null

if (-not (Test-Path $etlFile)) {
    Write-Host "  [!] 采集失败" -ForegroundColor Red
    exit 1
}

$etlSize = [math]::Round((Get-Item $etlFile).Length / 1MB, 1)
Write-Host "  [+] ETL: $etlSize MB" -ForegroundColor Green

# ============================================================
# Phase 2: 多维度分析
# ============================================================

function Run-XperfAnalysis {
    param(
        [string]$Action,
        [string]$OutputFile,
        [string]$Description
    )
    Write-Host "  [*] $Description..." -ForegroundColor Yellow -NoNewline
    # 将 action 字符串拆分为独立参数，避免 PowerShell 把 "dpcisr -dpc -bucket 1" 当作单个参数
    $actionTokens = $Action -split '\s+'
    $result = & xperf -i "$etlFile" -o "$OutputFile" -a @actionTokens 2>&1
    $exitCode = $LASTEXITCODE

    if (Test-Path $OutputFile) {
        $size = [math]::Round((Get-Item $OutputFile).Length / 1KB, 1)
        Write-Host " OK (${size} KB)" -ForegroundColor Green
    } else {
        Write-Host " 无数据" -ForegroundColor DarkGray
    }

    # 检查事件丢失
    $result | ForEach-Object {
        if ($_ -match "Events were lost") {
            Write-Host "      (有事件丢失，数据仍可用)" -ForegroundColor DarkYellow
        }
    }
}

# --- 2a: DPC/ISR 常规分析 ---
$dpcFile = Join-Path $outDir "${base}_dpcisr.txt"
Run-XperfAnalysis -Action "dpcisr" -OutputFile $dpcFile -Description "DPC/ISR 按模块分析"

# --- 2b: DPC/ISR 只看 DPC (不含 ISR) ---
$dpcOnlyFile = Join-Path $outDir "${base}_dpc_only.txt"
Run-XperfAnalysis -Action "dpcisr -dpc -bucket 1" -OutputFile $dpcOnlyFile `
    -Description "DPC 按模块+1秒直方图"

# --- 2c: CPU Profile 按进程/模块详细 (关键!) ---
$profileDetailFile = Join-Path $outDir "${base}_profile_detail.txt"
Run-XperfAnalysis -Action "profile -detail" -OutputFile $profileDetailFile `
    -Description "CPU 采样详情 (按进程+模块，定位热点函数)"

# --- 2d: CPU 使用率按进程 (排除 DPC/ISR) ---
$cswitchFile = Join-Path $outDir "${base}_cswitch_process.txt"
Run-XperfAnalysis -Action "cswitch -process -exc_dpcisr" -OutputFile $cswitchFile `
    -Description "CPU 使用率按进程 (排除 DPC/ISR)"

# --- 2e: DPC/ISR 时间区间分布 (2秒桶) ---
$dpcBucketFile = Join-Path $outDir "${base}_dpcisr_bucket.txt"
Run-XperfAnalysis -Action "dpcisr -summary -bucket 2" -OutputFile $dpcBucketFile `
    -Description "DPC/ISR 汇总+分布直方图"

# ============================================================
# Phase 3: 从 DPC 报告中提取关键摘要
# ============================================================

Write-Host "`n  [*] 生成关键摘要..." -ForegroundColor Yellow

$summaryFile = Join-Path $outDir "${base}_summary.txt"
$sb = [System.Text.StringBuilder]::new()

[void]$sb.AppendLine("=== 网络栈深层瓶颈分析摘要 ===")
[void]$sb.AppendLine("时间: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
[void]$sb.AppendLine("时长: ${Duration}s")
[void]$sb.AppendLine("ETL:  $etlFile ($etlSize MB)")
[void]$sb.AppendLine("")

# --- 提取 tcpip.sys DPC 详情 ---
if (Test-Path $dpcFile) {
    $dpcContent = Get-Content $dpcFile -Raw

    # DPC 总数
    if ($dpcContent -match 'All Module\s*=\s*(\d+)') {
        [void]$sb.AppendLine("[DPC 总调用数] $($Matches[1])")
    }

    # tcpip.sys CPU 占用
    $tcpipLine = $dpcContent -split "`n" | Where-Object { $_ -match 'tcpip\.sys\s*$' }
    if ($tcpipLine) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("[tcpip.sys DPC 各核心占用]")
        [void]$sb.AppendLine($tcpipLine)
    }

    # ndis.sys CPU 占用
    $ndisLine = $dpcContent -split "`n" | Where-Object { $_ -match 'ndis\.sys\s*$' }
    if ($ndisLine) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("[ndis.sys DPC 各核心占用]")
        [void]$sb.AppendLine($ndisLine)
    }

    # ISR 总数
    if ($dpcContent -match '(?s)Interrupt Info.*?Total\s*=\s*(\d+)') {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("[ISR 总调用数] $($Matches[1])")
    }
}

# --- 提取 DPC 按模块直方图 ---
if (Test-Path $dpcOnlyFile) {
    $dpcOnlyContent = Get-Content $dpcOnlyFile -Raw
    if ($dpcOnlyContent.Length -gt 10) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("=== DPC 详细直方图 (按模块) ===")
        $dpcOnlyLines = $dpcOnlyContent -split "`n" | Where-Object { $_ -match '\S' }
        [void]$sb.AppendLine(($dpcOnlyLines | Select-Object -First 80) -join "`n")
    }
}

# --- 提取 CPU Profile 详情 (热点函数) ---
if (Test-Path $profileDetailFile) {
    $profContent = Get-Content $profileDetailFile -Raw
    if ($profContent.Length -gt 10) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("=== CPU 采样热点 (按进程+模块) ===")
        $profLines = $profContent -split "`n" | Where-Object { $_ -match '\S' }
        [void]$sb.AppendLine(($profLines | Select-Object -First 60) -join "`n")
    }
}

# --- 提取 CPU 按进程 (排除 DPC/ISR) ---
if (Test-Path $cswitchFile) {
    $csContent = Get-Content $cswitchFile -Raw
    if ($csContent.Length -gt 10) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("=== CPU 使用 Top 进程 (排除 DPC/ISR) ===")
        $csLines = $csContent -split "`n" | Where-Object { $_ -match '\S' }
        [void]$sb.AppendLine(($csLines | Select-Object -First 40) -join "`n")
    }
}

# --- 提取 DPC 分布直方图 ---
if (Test-Path $dpcBucketFile) {
    $bucketContent = Get-Content $dpcBucketFile -Raw
    if ($bucketContent.Length -gt 10) {
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("=== DPC/ISR 分布直方图 ===")
        $bucketLines = $bucketContent -split "`n" | Where-Object { $_ -match '\S' }
        [void]$sb.AppendLine(($bucketLines | Select-Object -First 60) -join "`n")
    }
}

$sb.ToString() | Out-File -FilePath $summaryFile -Encoding UTF8

# ============================================================
# Phase 4: 输出文件列表
# ============================================================

Write-Host ""
Write-Host "  ==========================================" -ForegroundColor Cyan
Write-Host "  分析完成！文件列表:" -ForegroundColor Cyan
Write-Host "  ==========================================" -ForegroundColor Cyan
Write-Host ""

$files = @(
    @{ File = $dpcFile;           Desc = "DPC/ISR 按模块" },
    @{ File = $dpcOnlyFile;       Desc = "DPC 直方图" },
    @{ File = $profileDetailFile; Desc = "CPU 热点函数" },
    @{ File = $cswitchFile;       Desc = "CPU 按进程" },
    @{ File = $dpcBucketFile;     Desc = "DPC 分布直方图" },
    @{ File = $summaryFile;       Desc = "综合摘要" }
)

foreach ($f in $files) {
    if (Test-Path $f.File) {
        $sz = [math]::Round((Get-Item $f.File).Length / 1KB, 1)
        Write-Host "  $($f.Desc):" -ForegroundColor White
        Write-Host "    $($f.File) ($sz KB)" -ForegroundColor Gray
    }
}

Write-Host ""
Write-Host "  把以上 .txt 文件发给我分析，尤其是:" -ForegroundColor Yellow
Write-Host "    - ${base}_summary.txt          (综合摘要)" -ForegroundColor White
Write-Host "    - ${base}_profile_detail.txt   (CPU 热点函数)" -ForegroundColor White
Write-Host "    - ${base}_cswitch_process.txt   (CPU 按进程)" -ForegroundColor White
Write-Host "    - ${base}_dpcisr_bucket.txt     (DPC 分布)" -ForegroundColor White
Write-Host ""
