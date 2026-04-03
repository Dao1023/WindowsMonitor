#Requires -RunAsAdministrator
<#
.SYNOPSIS
    CPU 空闲分析工具
.DESCRIPTION
    诊断 CPU 待机占用偏高问题，逐秒采样、进程追踪、常见元凶一键排查、
    时钟分辨率检测，精确定位「谁在偷 CPU」。
.EXAMPLE
    .\CpuIdleAnalyzer.ps1
    .\CpuIdleAnalyzer.ps1 -Duration 60 -Threshold 8
#>

param(
    [int]$Duration = 30,
    [int]$Threshold = 5,
    [string]$LogPath = ""
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ($LogPath -eq "") {
    $logDir = Join-Path $PSScriptRoot "..\logs\cpu_idle"
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $LogPath = Join-Path $logDir "cpu_idle_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
}
Start-Transcript -Path $LogPath -Force -IncludeInvocationHeader | Out-Null

# ============================================================
# 工具函数
# ============================================================

function Write-Header($text) {
    Write-Host "`n$('─'*60)" -ForegroundColor Cyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host "$('─'*60)" -ForegroundColor Cyan
}

function Fmt-Percent($val) {
    "{0,5:N1}%" -f $val
}

function Get-Bar($percent, $width = 20) {
    $filled = [math]::Min([math]::Round($percent / 100 * $width), $width)
    $empty = $width - $filled
    $bar = ('█' * $filled) + ('░' * $empty)
    if ($percent -ge $Threshold * 3) { $color = "Red" }
    elseif ($percent -ge $Threshold * 2) { $color = "Yellow" }
    elseif ($percent -ge $Threshold) { $color = "DarkYellow" }
    else { $color = "Green" }
    return @{ Bar = $bar; Color = $color }
}

# ============================================================
# 开场信息
# ============================================================

Write-Host @"

  ╔══════════════════════════════════════════════════════╗
  ║     CPU 空闲分析工具 v1.0                            ║
  ╚══════════════════════════════════════════════════════╝

  采样时长: ${Duration}s
  告警阈值: ${Threshold}%
  时间: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')

"@ -ForegroundColor White

# ============================================================
# 模块 1：逐秒采样 + 进程追踪
# ============================================================

Write-Header "模块 1：CPU 逐秒采样 (${Duration}s)"

# 获取 CPU 核心数
$cpuCores = (Get-CimInstance Win32_Processor).NumberOfLogicalProcessors
if (-not $cpuCores) { $cpuCores = $env:NUMBER_OF_PROCESSORS }
Write-Host "  CPU 核心数: $cpuCores" -ForegroundColor Gray

# 构建性能计数器
$counters = @("\Processor(_Total)\% Processor Time")
for ($c = 0; $c -lt $cpuCores; $c++) {
    $counters += "\Processor($c)\% Processor Time"
}

# 预采样
Write-Host "  初始化计数器..." -ForegroundColor Gray
$testSample = Get-Counter -Counter "\Processor(_Total)\% Processor Time" -SampleInterval 1 -MaxSamples 1 -ErrorAction SilentlyContinue
if (-not $testSample) {
    Write-Host "  [!] 无法读取性能计数器，尝试重建..." -ForegroundColor Red
    lodctr /r 2>$null
    Start-Sleep 2
}

Write-Host "`n  监控中，请保持待机状态（不要操作电脑）:`n" -ForegroundColor White
$headerLine = "  $('时间'.PadRight(10)) $('总CPU%'.PadLeft(7))  核心分布"
Write-Host $headerLine -ForegroundColor Gray
Write-Host "  $('─'*75)" -ForegroundColor DarkGray

$samples = @()
$processSnapshots = @()
$overThresholdCount = 0

for ($i = 0; $i -lt $Duration; $i++) {
    $sample = Get-Counter -Counter $counters -SampleInterval 1 -MaxSamples 1 -ErrorAction SilentlyContinue

    $totalCpu = 0.0
    $coreValues = @($null) * $cpuCores

    if ($sample) {
        foreach ($cs in $sample.CounterSamples) {
            $val = [math]::Round($cs.CookedValue, 1)
            if ($cs.Path -match "\\Processor\(_Total\)\\") {
                $totalCpu = $val
            } elseif ($cs.Path -match "\\Processor\((\d+)\)\\") {
                $coreIdx = [int]$Matches[1]
                if ($coreIdx -lt $cpuCores) { $coreValues[$coreIdx] = $val }
            }
        }
    }

    # 进程快照
    $topProcs = Get-Process | Sort-Object CPU -Descending | Select-Object -First 15
    $procSnapshot = foreach ($p in $topProcs) {
        [PSCustomObject]@{
            Name = $p.ProcessName
            Id   = $p.Id
            CPU  = [math]::Round($p.CPU, 2)
        }
    }
    $processSnapshots += ,@($procSnapshot)

    # 核心分布柱状图
    $barInfo = Get-Bar $totalCpu
    $coreBar = ""
    foreach ($cv in $coreValues) {
        if ($null -eq $cv) { $coreBar += "?" }
        elseif ($cv -ge 50) { $coreBar += "█" }
        elseif ($cv -ge 20) { $coreBar += "▓" }
        elseif ($cv -ge 5)  { $coreBar += "▒" }
        else { $coreBar += "░" }
    }

    # 最高占用进程
    $topProc = if ($procSnapshot.Count -gt 0) { "$($procSnapshot[0].Name)($($procSnapshot[0].Id))" } else { "" }

    $time = Get-Date -Format "HH:mm:ss"

    Write-Host "  $($time.PadRight(10)) " -NoNewline
    Write-Host ("{0,6:N1}%" -f $totalCpu) -ForegroundColor $barInfo.Color -NoNewline
    Write-Host "  [$coreBar] " -ForegroundColor Gray -NoNewline
    Write-Host "$topProc" -ForegroundColor DarkGray

    if ($totalCpu -ge $Threshold) { $overThresholdCount++ }

    $samples += [PSCustomObject]@{
        Time       = $time
        TotalCpu   = $totalCpu
        CoreValues = $coreValues
        TopProcess = $topProc
    }
}

# ============================================================
# 模块 2：采样统计汇总
# ============================================================

Write-Header "模块 2：采样统计汇总"

if ($samples.Count -gt 0) {
    $cpuAvg = [math]::Round(($samples | Measure-Object TotalCpu -Average).Average, 1)
    $cpuMax = [math]::Round(($samples | Measure-Object TotalCpu -Maximum).Maximum, 1)
    $cpuMin = [math]::Round(($samples | Measure-Object TotalCpu -Minimum).Minimum, 1)
    $overPercent = [math]::Round($overThresholdCount / $samples.Count * 100, 1)

    Write-Host ""
    Write-Host "  CPU 平均: ${cpuAvg}%  |  最高: ${cpuMax}%  |  最低: ${cpuMin}%" -ForegroundColor White
    Write-Host "  超阈值($Threshold%)次数: $overThresholdCount / $($samples.Count) ($overPercent%)" -ForegroundColor $(if ($overPercent -gt 30) { "Red" } elseif ($overPercent -gt 10) { "Yellow" } else { "Green" })

    # 各核心平均占用
    Write-Host "`n  各核心平均占用:" -ForegroundColor Yellow
    for ($c = 0; $c -lt $cpuCores; $c++) {
        $coreSamples = $samples | ForEach-Object { $_.CoreValues[$c] } | Where-Object { $null -ne $_ }
        if ($coreSamples) {
            $coreAvg = [math]::Round(($coreSamples | Measure-Object -Average).Average, 1)
            $coreMax = [math]::Round(($coreSamples | Measure-Object -Maximum).Maximum, 1)
            $barInfo = Get-Bar $coreAvg
            $color = if ($coreAvg -gt 15) { "Red" } elseif ($coreAvg -gt 5) { "Yellow" } else { "Green" }
            Write-Host "    核心$($c.ToString().PadLeft(2)): 平均 " -NoNewline
            Write-Host ("{0,5:N1}%" -f $coreAvg) -ForegroundColor $color -NoNewline
            Write-Host "  最高 " -NoNewline
            Write-Host ("{0,5:N1}%" -f $coreMax) -ForegroundColor Gray -NoNewline
            Write-Host "  $($barInfo.Bar)" -ForegroundColor $barInfo.Color
        }
    }

    $highCoreCount = 0
    for ($c = 0; $c -lt $cpuCores; $c++) {
        $coreSamples = $samples | ForEach-Object { $_.CoreValues[$c] } | Where-Object { $null -ne $_ }
        if ($coreSamples) {
            $coreAvg = ($coreSamples | Measure-Object -Average).Average
            if ($coreAvg -gt 10) { $highCoreCount++ }
        }
    }

    Write-Host ""
    if ($highCoreCount -eq 0) {
        Write-Host "  [OK] 所有核心平均占用正常 (<10%)" -ForegroundColor Green
    } elseif ($highCoreCount -le 2) {
        Write-Host "  [!] 仅 $highCoreCount 个核心占用偏高 → 单核瓶颈（某进程或中断绑核）" -ForegroundColor Yellow
    } else {
        Write-Host "  [!!] $highCoreCount 个核心占用偏高 → 多核负载（后台服务或系统级问题）" -ForegroundColor Red
    }

    # 进程排行榜：累计 CPU 时间变化
    Write-Host "`n  进程 CPU 排行榜（采样期间累计 CPU 时间变化）:" -ForegroundColor Yellow
    Write-Host "  $('─'*50)" -ForegroundColor DarkGray

    if ($processSnapshots.Count -ge 2) {
        $firstSnap = $processSnapshots[0]
        $lastSnap = $processSnapshots[-1]

        $cpuDelta = @{}
        foreach ($p in $lastSnap) {
            $cpuDelta[$p.Name + "_" + $p.Id] = @{ Name = $p.Name; Id = $p.Id; EndCPU = $p.CPU }
        }
        foreach ($p in $firstSnap) {
            $key = $p.Name + "_" + $p.Id
            if ($cpuDelta.ContainsKey($key)) {
                $cpuDelta[$key].Delta = [math]::Round($cpuDelta[$key].EndCPU - $p.CPU, 2)
            }
        }

        $rankList = $cpuDelta.Values | Where-Object { $_.Delta -gt 0 } | Sort-Object Delta -Descending | Select-Object -First 10
        $rank = 1
        foreach ($entry in $rankList) {
            $color = if ($entry.Delta -gt 20) { "Red" } elseif ($entry.Delta -gt 5) { "Yellow" } else { "Gray" }
            Write-Host "  $rank. $($entry.Name) (PID:$($entry.Id)) → +$($entry.Delta)s CPU" -ForegroundColor $color
            $rank++
        }
        if ($rank -eq 1) {
            Write-Host "  采样期间无进程有显著 CPU 消耗" -ForegroundColor Green
        }
    }
}

# ============================================================
# 模块 3：常见元凶一键排查
# ============================================================

Write-Header "模块 3：常见元凶排查"

$culpritChecks = @(
    @{
        Name = "SysMain (预加载)"
        Check = { $svc = Get-Service SysMain -ErrorAction SilentlyContinue; $svc }
        Fix = "Disable-ScheduledTask -TaskName 'SysMain' 2>`$null; sc.exe config SysMain start=disabled; sc.exe stop SysMain"
        Status = {
            param($svc)
            if (-not $svc) { return @{ Mark = "[?]"; Color = "Gray"; Msg = "未找到" } }
            if ($svc.Status -eq "Running") { return @{ Mark = "[!!]"; Color = "Red"; Msg = "运行中 - 预加载吃CPU和内存，机械硬盘尤为明显" } }
            if ($svc.StartType -ne "Disabled") { return @{ Mark = "[!]"; Color = "Yellow"; Msg = "已停止但未禁用 (启动类型: $($svc.StartType))" } }
            return @{ Mark = "[OK]"; Color = "Green"; Msg = "已禁用" }
        }
    },
    @{
        Name = "Windows 搜索索引 (WSearch)"
        Check = { $svc = Get-Service WSearch -ErrorAction SilentlyContinue; $svc }
        Fix = "sc.exe stop WSearch; sc.exe config WSearch start=disabled"
        Status = {
            param($svc)
            if (-not $svc) { return @{ Mark = "[?]"; Color = "Gray"; Msg = "未找到" } }
            if ($svc.Status -eq "Running") { return @{ Mark = "[!]"; Color = "Yellow"; Msg = "运行中 - 后台建索引会持续消耗CPU" } }
            if ($svc.StartType -eq "Automatic") { return @{ Mark = "[!]"; Color = "Yellow"; Msg = "已停止但自动启动 (启动类型: $($svc.StartType))" } }
            return @{ Mark = "[OK]"; Color = "Green"; Msg = "已停止或禁用" }
        }
    },
    @{
        Name = "微软遥测 (DiagTrack)"
        Check = { $svc = Get-Service DiagTrack -ErrorAction SilentlyContinue; $svc }
        Fix = "sc.exe stop DiagTrack; sc.exe config DiagTrack start=disabled"
        Status = {
            param($svc)
            if (-not $svc) { return @{ Mark = "[?]"; Color = "Gray"; Msg = "未找到" } }
            if ($svc.Status -eq "Running") { return @{ Mark = "[!!]"; Color = "Red"; Msg = "运行中 - 遥测数据收集和上传消耗CPU" } }
            if ($svc.StartType -ne "Disabled") { return @{ Mark = "[!]"; Color = "Yellow"; Msg = "已停止但未禁用 (启动类型: $($svc.StartType))" } }
            return @{ Mark = "[OK]"; Color = "Green"; Msg = "已禁用" }
        }
    },
    @{
        Name = "Windows Update (wuauserv)"
        Check = { $svc = Get-Service wuauserv -ErrorAction SilentlyContinue; $svc }
        Fix = "sc.exe stop wuauserv; sc.exe config wuauserv start=manual"
        Status = {
            param($svc)
            if (-not $svc) { return @{ Mark = "[?]"; Color = "Gray"; Msg = "未找到" } }
            if ($svc.Status -eq "Running") { return @{ Mark = "[!]"; Color = "Yellow"; Msg = "运行中 - 可能正在后台下载/安装更新" } }
            return @{ Mark = "[OK]"; Color = "Green"; Msg = "已停止 (启动类型: $($svc.StartType))" }
        }
    },
    @{
        Name = "Defender 扫描 (MsMpEng)"
        Check = { $proc = Get-Process MsMpEng -ErrorAction SilentlyContinue; $svc = Get-Service WinDefend -ErrorAction SilentlyContinue; @{ Proc = $proc; Svc = $svc } }
        Fix = "# Defender 不建议完全禁用，可添加排除项减少扫描:`n# Add-MpPreference -ExclusionPath 'D:\LargeFolder'"
        Status = {
            param($obj)
            if ($obj.Proc) {
                $cpuSec = [math]::Round($obj.Proc.CPU, 1)
                $memMB = [math]::Round($obj.Proc.WorkingSet64 / 1MB)
                if ($cpuSec -gt 50) { return @{ Mark = "[!!]"; Color = "Red"; Msg = "运行中 - 累计CPU: ${cpuSec}s, 内存: ${memMB}MB, 可能正在扫描" } }
                return @{ Mark = "[!]"; Color = "Yellow"; Msg = "运行中 - 累计CPU: ${cpuSec}s, 内存: ${memMB}MB" }
            }
            return @{ Mark = "[OK]"; Color = "Green"; Msg = "未运行" }
        }
    },
    @{
        Name = "后台 UWP 应用"
        Check = {
            $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications"
            $globalVal = (Get-ItemProperty $regPath -Name "GlobalUserDisabled" -ErrorAction SilentlyContinue).GlobalUserDisabled
            @{ GlobalDisabled = $globalVal }
        }
        Fix = "# 禁用所有后台应用:`nSet-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' -Name 'GlobalUserDisabled' -Value 1"
        Status = {
            param($obj)
            if ($obj.GlobalDisabled -eq 1) { return @{ Mark = "[OK]"; Color = "Green"; Msg = "已禁用后台应用" } }
            return @{ Mark = "[!]"; Color = "Yellow"; Msg = "后台应用允许运行 (GlobalUserDisabled ≠ 1)" }
        }
    },
    @{
        Name = "计划任务（频繁触发）"
        Check = {
            $tasks = Get-ScheduledTask | Where-Object {
                $_.State -eq "Ready" -and
                $_.TaskPath -notlike "\Microsoft\Windows\*" -and
                $_.Author -notlike "*Microsoft*"
            } | Select-Object -First 20
            $tasks
        }
        Fix = "# 检查特定任务: Get-ScheduledTask | Where-Object {`$_.State -eq 'Ready'} | Format-Table TaskName,State,Author`n# 禁用: Disable-ScheduledTask -TaskName '任务名'"
        Status = {
            param($tasks)
            if (-not $tasks -or $tasks.Count -eq 0) {
                return @{ Mark = "[OK]"; Color = "Green"; Msg = "无非系统计划任务" }
            }
            return @{ Mark = "[!]"; Color = "Yellow"; Msg = "发现 $($tasks.Count) 个非系统计划任务（详见下方列表）" }
        }
    },
    @{
        Name = "电源方案"
        Check = { powercfg /getactivescheme }
        Fix = "powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c  # 高性能"
        Status = {
            param($scheme)
            if ($scheme -match "高性能|High performance") {
                return @{ Mark = "[OK]"; Color = "Green"; Msg = "已使用高性能方案" }
            }
            return @{ Mark = "[!]"; Color = "Yellow"; Msg = "当前非高性能方案，可能影响 CPU 调度" }
        }
    }
)

Write-Host ""

foreach ($check in $culpritChecks) {
    $result = & $check.Check
    $status = & $check.Status $result

    Write-Host "  $($status.Mark) $($check.Name): " -ForegroundColor $status.Color -NoNewline
    Write-Host $status.Msg -ForegroundColor White

    if ($check.Name -like "*计划任务*" -and $result -and $result.Count -gt 0) {
        foreach ($t in $result) {
            Write-Host "      - $($t.TaskName) (作者: $($t.Author))" -ForegroundColor DarkGray
        }
    }

    if ($status.Mark -ne "[OK]" -and $status.Mark -ne "[?]") {
        Write-Host "      修复: $($check.Fix)" -ForegroundColor DarkCyan
    }
}

# ============================================================
# 模块 4：时钟分辨率检测
# ============================================================

Write-Header "模块 4：时钟分辨率检测"

# 通过 NtQueryTimerResolution 获取系统定时器分辨率
$code = @'
using System;
using System.Runtime.InteropServices;

public class TimerRes {
    [DllImport("ntdll.dll")]
    public static extern int NtQueryTimerResolution(
        out uint MaximumResolution,
        out uint MinimumResolution,
        out uint CurrentResolution);

    public static uint GetCurrent() {
        uint max, min, current;
        NtQueryTimerResolution(out max, out min, out current);
        return current;
    }
}
'@

try {
    Add-Type -TypeDefinition $code -ErrorAction Stop
    $currentRes100ns = [TimerRes]::GetCurrent()
    $currentResMs = [math]::Round($currentRes100ns / 10000, 2)

    Write-Host ""
    Write-Host "  当前系统定时器分辨率: ${currentResMs}ms ($currentRes100ns x100ns)" -ForegroundColor White

    if ($currentResMs -le 1.0) {
        Write-Host "  [!!] 分辨率极低 (${currentResMs}ms)，远低于默认 15.6ms" -ForegroundColor Red
        Write-Host "      某些软件将定时器分辨率从默认 15.6ms 降到了最低" -ForegroundColor Red
        Write-Host "      这会阻止 CPU 进入深度节能状态 (C-State)" -ForegroundColor Red
    } elseif ($currentResMs -le 5.0) {
        Write-Host "  [!] 分辨率偏低 (${currentResMs}ms)，默认应为 15.6ms" -ForegroundColor Yellow
        Write-Host "      有软件正在降低定时器分辨率，可能影响 CPU 节能" -ForegroundColor Yellow
    } elseif ($currentResMs -le 10.0) {
        Write-Host "  [!] 分辨率略低 (${currentResMs}ms)，接近但低于默认 15.6ms" -ForegroundColor DarkYellow
    } else {
        Write-Host "  [OK] 分辨率正常 (${currentResMs}ms)，CPU 可正常进入节能状态" -ForegroundColor Green
    }
} catch {
    Write-Host "  [?] 无法查询定时器分辨率: $($_.Exception.Message)" -ForegroundColor Gray
    $currentResMs = $null
}

# 通过 powercfg /energy 推断（如果可用）
Write-Host "`n  检测提高定时器分辨率的进程:" -ForegroundColor Yellow

# 常见会降低定时器分辨率的进程
$timerHogs = @(
    @{ Name = "chrome";       Desc = "Google Chrome" },
    @{ Name = "msedge";       Desc = "Microsoft Edge" },
    @{ Name = "firefox";      Desc = "Firefox" },
    @{ Name = "Discord";      Desc = "Discord" },
    @{ Name = "Spotify";      Desc = "Spotify" },
    @{ Name = "WINWORD";      Desc = "Microsoft Word" },
    @{ Name = "EXCEL";        Desc = "Microsoft Excel" },
    @{ Name = "POWERPNT";     Desc = "Microsoft PowerPoint" },
    @{ Name = "vlc";          Desc = "VLC 播放器" },
    @{ Name = "WebExMTA";     Desc = "WebEx" },
    @{ Name = "zoom";         Desc = "Zoom" },
    @{ Name = "ApplicationFrameHost"; Desc = "UWP 应用宿主" }
)

$foundHogs = @()
foreach ($hog in $timerHogs) {
    $proc = Get-Process -Name $hog.Name -ErrorAction SilentlyContinue
    if ($proc) {
        $foundHogs += $hog
    }
}

if ($foundHogs.Count -gt 0) {
    Write-Host "  以下进程可能会降低定时器分辨率:" -ForegroundColor Yellow
    foreach ($h in $foundHogs) {
        Write-Host "    - $($h.Desc) ($($h.Name))" -ForegroundColor Yellow
    }
    Write-Host "`n  说明: 关闭这些应用后观察定时器分辨率是否恢复到 15.6ms" -ForegroundColor Gray
} else {
    Write-Host "  未检测到已知会降低定时器分辨率的进程" -ForegroundColor Green
}

Write-Host "`n  提示: 可运行 powercfg /energy 生成完整能耗报告" -ForegroundColor DarkGray

# ============================================================
# 模块 5：诊断结论和修复建议
# ============================================================

Write-Header "模块 5：诊断结论和修复建议"

$actions = @()

# 根据采样结果
if ($samples.Count -gt 0) {
    if ($cpuAvg -gt 20) {
        $actions += "[紧急] CPU 平均占用 ${cpuAvg}%，远超正常待机水平 (<5%)"
    } elseif ($cpuAvg -gt 10) {
        $actions += "[警告] CPU 平均占用 ${cpuAvg}%，高于正常待机水平 (<5%)"
    } elseif ($cpuAvg -gt 5) {
        $actions += "[注意] CPU 平均占用 ${cpuAvg}%，略高于理想值"
    }

    if ($overPercent -gt 50) {
        $actions += "[紧急] $overPercent% 的时间超过阈值 ${Threshold}%，CPU 持续偏高"
    }

    # 单核瓶颈判断
    if ($highCoreCount -gt 0 -and $highCoreCount -le 2) {
        $actions += "[诊断] 单核瓶颈：只有 $highCoreCount 个核心负载偏高，可能是特定进程绑核或中断集中"
    } elseif ($highCoreCount -gt 2) {
        $actions += "[诊断] 多核负载：$highCoreCount 个核心负载偏高，通常是后台服务或系统级问题"
    }
}

# 根据元凶检查
$sysMain = Get-Service SysMain -ErrorAction SilentlyContinue
if ($sysMain -and $sysMain.Status -eq "Running") {
    $actions += "[修复] 禁用 SysMain: sc.exe stop SysMain; sc.exe config SysMain start=disabled"
}

$diagTrack = Get-Service DiagTrack -ErrorAction SilentlyContinue
if ($diagTrack -and $diagTrack.Status -eq "Running") {
    $actions += "[修复] 禁用遥测: sc.exe stop DiagTrack; sc.exe config DiagTrack start=disabled"
}

$wsearch = Get-Service WSearch -ErrorAction SilentlyContinue
if ($wsearch -and $wsearch.Status -eq "Running") {
    $actions += "[修复] 停止搜索索引: sc.exe stop WSearch; sc.exe config WSearch start=disabled"
}

# 时钟分辨率
if ($null -ne $currentResMs -and $currentResMs -lt 5.0) {
    $actions += "[优化] 定时器分辨率 ${currentResMs}ms 偏低，关闭 Chrome/Edge/Discord 等应用后观察"
}

# 电源方案
$powerScheme = powercfg /getactivescheme
if ($powerScheme -notmatch "高性能|High performance") {
    $actions += "[优化] 切换高性能电源方案: powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
}

# 后台应用
$regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications"
$bgVal = (Get-ItemProperty $regPath -Name "GlobalUserDisabled" -ErrorAction SilentlyContinue).GlobalUserDisabled
if ($bgVal -ne 1) {
    $actions += "[优化] 禁用后台应用: Set-ItemProperty -Path '$regPath' -Name 'GlobalUserDisabled' -Value 1"
}

# 输出结论
Write-Host ""
if ($actions.Count -gt 0) {
    Write-Host "  发现 $($actions.Count) 项问题/建议:`n" -ForegroundColor Yellow
    $i = 1
    foreach ($a in $actions) {
        $color = if ($a -match "^\[紧急\]|^\[修复\]") { "Red" }
                 elseif ($a -match "^\[警告\]|^\[优化\]") { "Yellow" }
                 elseif ($a -match "^\[注意\]") { "DarkYellow" }
                 else { "White" }
        Write-Host "  $i. " -ForegroundColor White -NoNewline
        Write-Host $a -ForegroundColor $color
        Write-Host ""
        $i++
    }

    Write-Host "  ── 可直接复制执行的命令 ──" -ForegroundColor Cyan
    Write-Host ""
    $fixCommands = $actions | Where-Object { $_ -match "^\[修复\]|^\[优化\]" }
    foreach ($cmd in $fixCommands) {
        $psCmd = ($cmd -replace "^\[(?:修复|优化)\]\s*", "")
        Write-Host "    $psCmd" -ForegroundColor White
    }
} else {
    Write-Host "  [OK] CPU 待机状态良好，未发现明显问题" -ForegroundColor Green
}

Write-Host ""
Write-Host "$('='*60)" -ForegroundColor Cyan
Write-Host "  分析完成" -ForegroundColor Green
Write-Host "$('='*60)`n" -ForegroundColor Cyan

Stop-Transcript | Out-Null
Write-Host "  日志已保存到: $LogPath" -ForegroundColor Green
Write-Host "  把日志发给我分析`n" -ForegroundColor Gray
