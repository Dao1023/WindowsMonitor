<#
.SYNOPSIS
    实时系统性能监控面板
.DESCRIPTION
    在控制台显示实时 CPU、内存、磁盘、网络状态。
    按 Ctrl+C 退出。
.EXAMPLE
    .\RealtimeMonitor.ps1
    .\RealtimeMonitor.ps1 -Interval 2 -TopN 8
#>

param(
    [int]$Interval = 1,
    [int]$TopN = 5
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 保存光标位置用于刷新
$Host.UI.RawUI.WindowSize | Out-Null

function Format-Bar($value, $max = 100, $width = 30) {
    $filled = [math]::Floor(($value / $max) * $width)
    $empty = $width - $filled
    $bar = ("█" * $filled) + ("░" * $empty)
    $pct = [math]::Round($value, 1)

    $color = if ($value -gt 80) { "Red" }
             elseif ($value -gt 50) { "Yellow" }
             else { "Green" }

    Write-Host "[$bar] " -ForegroundColor $color -NoNewline
    Write-Host ("{0,5}%" -f $pct) -ForegroundColor $color
}

function Format-Size($bytes) {
    if ($bytes -ge 1GB) { "{0:N1} GB" -f ($bytes / 1GB) }
    elseif ($bytes -ge 1MB) { "{0:N1} MB" -f ($bytes / 1MB) }
    elseif ($bytes -ge 1KB) { "{0:N1} KB" -f ($bytes / 1KB) }
    else { "$bytes B" }
}

function Get-BarColor($value) {
    if ($value -gt 80) { "Red" }
    elseif ($value -gt 50) { "Yellow" }
    else { "Green" }
}

# 获取初始网络数据
$prevNetIn = 0
$prevNetOut = 0
$prevTime = Get-Date

try {
    $prevStats = Get-NetAdapterStatistics | Where-Object { $_.ReceivedBytes -gt 0 }
    if ($prevStats) {
        $prevNetIn = ($prevStats | Measure-Object ReceivedBytes -Sum).Sum
        $prevNetOut = ($prevStats | Measure-Object SentBytes -Sum).Sum
    }
} catch {}

Write-Host "`n  实时系统监控 (每 ${Interval}s 刷新, Ctrl+C 退出)`n" -ForegroundColor Cyan

# 主循环
while ($true) {
    $timestamp = Get-Date -Format "HH:mm:ss"

    # 收集数据
    $cpu = (Get-Counter "\Processor Information(_Total)\% Processor Time" -SampleInterval 0.5).CounterSamples.CookedValue
    $os = Get-CimInstance Win32_OperatingSystem
    $totalMem = $os.TotalVisibleMemorySize * 1KB
    $freeMem = $os.FreePhysicalMemory * 1KB
    $usedMemPct = (($totalMem - $freeMem) / $totalMem) * 100

    # 磁盘
    try {
        $diskTime = (Get-Counter "\PhysicalDisk(_Total)\% Disk Time" -SampleInterval 0.5).CounterSamples.CookedValue
        $diskQueue = (Get-Counter "\PhysicalDisk(_Total)\Current Disk Queue Length" -SampleInterval 0.5).CounterSamples.CookedValue
        $diskReadLat = (Get-Counter "\PhysicalDisk(_Total)\Avg. Disk sec/Read" -SampleInterval 0.5).CounterSamples.CookedValue * 1000
        $diskWriteLat = (Get-Counter "\PhysicalDisk(_Total)\Avg. Disk sec/Write" -SampleInterval 0.5).CounterSamples.CookedValue * 1000
    } catch {
        $diskTime = 0; $diskQueue = 0; $diskReadLat = 0; $diskWriteLat = 0
    }

    # 网络
    $currTime = Get-Date
    $netInSpeed = 0; $netOutSpeed = 0
    try {
        $currStats = Get-NetAdapterStatistics | Where-Object { $_.ReceivedBytes -gt 0 }
        if ($currStats) {
            $currNetIn = ($currStats | Measure-Object ReceivedBytes -Sum).Sum
            $currNetOut = ($currStats | Measure-Object SentBytes -Sum).Sum
            $elapsed = ($currTime - $prevTime).TotalSeconds
            if ($elapsed -gt 0) {
                $netInSpeed = ($currNetIn - $prevNetIn) / $elapsed
                $netOutSpeed = ($currNetOut - $prevNetOut) / $elapsed
            }
            $prevNetIn = $currNetIn
            $prevNetOut = $currNetOut
        }
    } catch {}
    $prevTime = $currTime

    # Top 进程
    $topCpu = Get-Process | Where-Object { $_.CPU -gt 0 } |
        Sort-Object CPU -Descending | Select-Object -First $TopN

    $topMem = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First $TopN

    # 渲染面板
    Clear-Host
    Write-Host "  ┌─────────────────────────────────────────────────┐" -ForegroundColor DarkGray
    Write-Host "  │  实时系统监控面板  │  $timestamp  │  ${Interval}s 刷新  │" -ForegroundColor Cyan
    Write-Host "  └─────────────────────────────────────────────────┘" -ForegroundColor DarkGray

    # CPU
    Write-Host "`n  CPU 使用率" -ForegroundColor White
    Write-Host "  " -NoNewline; Format-Bar $cpu

    # 内存
    Write-Host "`n  内存使用" -ForegroundColor White
    Write-Host "  " -NoNewline; Format-Bar $usedMemPct
    Write-Host "  可用: $(Format-Size $freeMem) / $(Format-Size $totalMem)" -ForegroundColor Gray

    # 磁盘
    Write-Host "`n  磁盘活动" -ForegroundColor White
    Write-Host "  " -NoNewline; Format-Bar $diskTime
    Write-Host "  队列: $([math]::Round($diskQueue,1)) | 读延迟: $([math]::Round($diskReadLat,1))ms | 写延迟: $([math]::Round($diskWriteLat,1))ms" -ForegroundColor Gray

    # 网络
    Write-Host "`n  网络流量" -ForegroundColor White
    Write-Host "  ↓ 下载: $(Format-Size $netInSpeed)/s  │  ↑ 上传: $(Format-Size $netOutSpeed)/s" -ForegroundColor Cyan

    # Top CPU 进程
    Write-Host "`n  ── CPU Top $TopN ──────────────────────────────────" -ForegroundColor DarkGray
    Write-Host ("  {0,-25} {1,10} {2,12}" -f "进程", "CPU(s)", "内存") -ForegroundColor Gray
    foreach ($p in $topCpu) {
        $name = $p.ProcessName.Substring(0, [math]::Min(25, $p.ProcessName.Length))
        Write-Host ("  {0,-25} {1,10:N1} {2,12}" -f $name, $p.CPU, (Format-Size $p.WorkingSet64))
    }

    # Top 内存进程
    Write-Host "`n  ── 内存 Top $TopN ─────────────────────────────────" -ForegroundColor DarkGray
    Write-Host ("  {0,-25} {1,12} {2,10}" -f "进程", "内存", "CPU(s)") -ForegroundColor Gray
    foreach ($p in $topMem) {
        $name = $p.ProcessName.Substring(0, [math]::Min(25, $p.ProcessName.Length))
        Write-Host ("  {0,-25} {1,12} {2,10:N1}" -f $name, (Format-Size $p.WorkingSet64), $p.CPU)
    }

    Write-Host "`n  ─────────────────────────────────────────────────" -ForegroundColor DarkGray
    Write-Host "  按 Ctrl+C 退出" -ForegroundColor DarkGray

    Start-Sleep -Seconds ($Interval - 1)
}
