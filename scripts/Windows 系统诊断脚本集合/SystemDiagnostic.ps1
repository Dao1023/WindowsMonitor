#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Windows 系统卡顿全面诊断工具
.DESCRIPTION
    分析 DPC/ISR 延迟、系统资源、驱动问题、磁盘性能等，生成综合诊断报告。
    需要管理员权限运行。
.EXAMPLE
    .\SystemDiagnostic.ps1
    .\SystemDiagnostic.ps1 -Duration 15 -OutputPath ".\report.html"
#>

param(
    [int]$Duration = 10,
    [string]$OutputPath = "",
    [string]$LogPath = "",
    [switch]$NoMonitor
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ============================================================
# 工具函数
# ============================================================

function Write-Section($title) {
    Write-Host "`n$('='*60)" -ForegroundColor Cyan
    Write-Host "  $title" -ForegroundColor Cyan
    Write-Host "$('='*60)" -ForegroundColor Cyan
}

function Write-SubSection($title) {
    Write-Host "`n--- $title ---" -ForegroundColor Yellow
}

function Format-Size($bytes) {
    if ($bytes -ge 1GB) { "{0:N2} GB" -f ($bytes / 1GB) }
    elseif ($bytes -ge 1MB) { "{0:N2} MB" -f ($bytes / 1MB) }
    elseif ($bytes -ge 1KB) { "{0:N2} KB" -f ($bytes / 1KB) }
    else { "$bytes B" }
}

function Format-Percent($value) {
    $pct = [math]::Round($value, 1)
    $color = if ($pct -gt 80) { "Red" } elseif ($pct -gt 50) { "Yellow" } else { "Green" }
    Write-Host "  ${pct}%" -ForegroundColor $color -NoNewline
}

function Get-StatusIcon($value, $warnThreshold, $badThreshold) {
    if ($value -gt $badThreshold) { "[!!]" }
    elseif ($value -gt $warnThreshold) { "[!]" }
    else { "[OK]" }
}

# ============================================================
# 1. 系统基本信息
# ============================================================

function Get-SystemInfo {
    Write-Section "系统基本信息"

    $os = Get-CimInstance Win32_OperatingSystem
    $cpu = Get-CimInstance Win32_Processor
    $gpu = Get-CimInstance Win32_VideoController
    $mem = Get-CimInstance Win32_PhysicalMemory | Measure-Object Capacity -Sum
    $powerPlan = powercfg /getactivescheme

    Write-Host "  操作系统: $($os.Caption) ($($os.Version))"
    Write-Host "  计算机名: $env:COMPUTERNAME"
    Write-Host "  系统启动: $($os.ConvertToDateTime($os.LastBootUpTime).ToString('yyyy-MM-dd HH:mm:ss'))"
    $uptime = (Get-Date) - $os.ConvertToDateTime($os.LastBootUpTime)
    Write-Host "  运行时间: $($uptime.Days)天 $($uptime.Hours)小时 $($uptime.Minutes)分钟"

    Write-SubSection "CPU"
    Write-Host "  处理器:   $($cpu.Name)"
    Write-Host "  核心/线程: $($cpu.NumberOfCores)核 / $($cpu.NumberOfLogicalProcessors)线程"
    Write-Host "  最大频率: $($cpu.MaxClockSpeed) MHz"

    Write-SubSection "内存"
    $totalMem = $mem.Sum
    $freeMem = $os.FreePhysicalMemory * 1MB
    $usedMem = $totalMem - $freeMem
    $memPct = ($usedMem / $totalMem) * 100
    Write-Host "  总内存:   $(Format-Size $totalMem)"
    Write-Host "  已使用:   $(Format-Size $usedMem) ($([math]::Round($memPct, 1))%)"
    Write-Host "  可用:     $(Format-Size $freeMem)"

    Write-SubSection "GPU"
    foreach ($g in $gpu) {
        Write-Host "  显卡:     $($g.Name)"
        Write-Host "  驱动版本: $($g.DriverVersion)"
        Write-Host "  驱动日期: $($g.DriverDate.ToString('yyyy-MM-dd'))"
        if ($g.AdapterRAM) {
            Write-Host "  显存:     $(Format-Size $g.AdapterRAM)"
        }
    }

    Write-SubSection "电源方案"
    if ($powerPlan -match "([^ ]+)$") {
        $planName = (powercfg /query $Matches[1] | Select-String "友好名称" | Select-Object -First 1)
        Write-Host "  当前方案: $powerPlan"
    }

    return @{
        OS = $os.Caption
        CPU = $cpu.Name
        TotalMem = $totalMem
        MemPct = $memPct
    }
}

# ============================================================
# 2. 进程分析 - Top 资源消耗
# ============================================================

function Get-TopProcesses {
    Write-Section "资源占用 Top 进程"

    Write-SubSection "CPU 占用 Top 15"
    $cpuProcs = Get-Process | Where-Object { $_.CPU -gt 0 } |
        Sort-Object CPU -Descending | Select-Object -First 15

    Write-Host ("  {0,-30} {1,10} {2,10} {3,8}" -f "进程名", "CPU(秒)", "内存", "线程数")
    Write-Host ("  {0,-30} {1,10} {2,10} {3,8}" -f ("-"*28), ("-"*10), ("-"*10), ("-"*8))
    foreach ($p in $cpuProcs) {
        $mem = if ($p.WorkingSet64) { Format-Size $p.WorkingSet64 } else { "N/A" }
        Write-Host ("  {0,-30} {1,10:N1} {2,10} {3,8}" -f `
            $p.ProcessName.Substring(0, [math]::Min(30, $p.ProcessName.Length)), `
            $p.CPU, $mem, $p.Threads.Count)
    }

    Write-SubSection "内存占用 Top 15"
    $memProcs = Get-Process | Sort-Object WorkingSet64 -Descending | Select-Object -First 15

    Write-Host ("  {0,-30} {1,12} {2,10} {3,10}" -f "进程名", "内存", "CPU(秒)", "句柄数")
    Write-Host ("  {0,-30} {1,12} {2,10} {3,10}" -f ("-"*28), ("-"*12), ("-"*10), ("-"*10))
    foreach ($p in $memProcs) {
        Write-Host ("  {0,-30} {1,12} {2,10:N1} {3,10}" -f `
            $p.ProcessName.Substring(0, [math]::Min(30, $p.ProcessName.Length)), `
            (Format-Size $p.WorkingSet64), $p.CPU, $p.HandleCount)
    }

    Write-SubSection "句柄数 Top 10 (可能泄漏)"
    $handleProcs = Get-Process | Sort-Object HandleCount -Descending | Select-Object -First 10
    foreach ($p in $handleProcs) {
        $icon = Get-StatusIcon $p.HandleCount 5000 10000
        Write-Host "  $icon $($p.ProcessName): $($p.HandleCount) 个句柄"
    }

    Write-SubSection "线程数 Top 10"
    $threadProcs = Get-Process | Sort-Object -Property @{E={$_.Threads.Count}} -Descending | Select-Object -First 10
    foreach ($p in $threadProcs) {
        Write-Host "  $($p.ProcessName): $($p.Threads.Count) 个线程"
    }
}

# ============================================================
# 3. DPC / 中断延迟分析
# ============================================================

function Get-DpcLatencyInfo {
    Write-Section "DPC / 中断延迟分析"

    # 使用 xperf 检查是否可用
    $xperfAvailable = Get-Command xperf -ErrorAction SilentlyContinue

    if ($xperfAvailable) {
        Write-Host "  检测到 Windows Performance Toolkit (xperf)" -ForegroundColor Green
        Write-Host "  提示: 如需详细 DPC 分析，可运行:" -ForegroundColor Gray
        Write-Host "    xperf -on base+interrupt+dpc" -ForegroundColor Gray
        Write-Host "    (等待几秒后) xperf -d dpc.etl" -ForegroundColor Gray
    } else {
        Write-Host "  未检测到 xperf，使用 WMI 替代方案" -ForegroundColor Yellow
    }

    Write-SubSection "中断 / DPC 统计 (WMI)"
    try {
        $perfData = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -ErrorAction Stop
        $total = $perfData | Where-Object { $_.Name -eq "_Total" }

        if ($total) {
            Write-Host "  中断时间占比: $($total.InterruptsPercent)%"
            Write-Host "  DPC 队列深度: $($total.DPCsQueuedPersec) /秒"

            $icon = Get-StatusIcon $total.InterruptsPercent 5 15
            if ($total.InterruptsPercent -gt 15) {
                Write-Host "  $icon 中断时间占比过高！可能有驱动问题" -ForegroundColor Red
            } elseif ($total.InterruptsPercent -gt 5) {
                Write-Host "  $icon 中断时间占比较高，建议关注" -ForegroundColor Yellow
            } else {
                Write-Host "  $icon 中断时间正常" -ForegroundColor Green
            }
        }
    } catch {
        Write-Host "  无法获取 DPC/中断性能计数器" -ForegroundColor Red
    }

    Write-SubSection "可能的高延迟驱动"
    # 分析驱动列表，标记已知问题驱动
    $knownProblemDrivers = @{
        "ndis.sys" = "网络驱动 (常见延迟源)"
        "nvlddmkm.sys" = "NVIDIA 显卡驱动"
        "atikmdag.sys" = "AMD 显卡驱动"
        "dxgkrnl.sys" = "DirectX 图形内核"
        "HDAudBus.sys" = "高清音频总线"
        "usbport.sys" = "USB 端口驱动"
        "storport.sys" = "存储端口驱动"
        "netio.sys" = "网络 I/O"
        "tcpip.sys" = "TCP/IP 协议栈"
        "ndu.sys" = "网络数据使用监控 (已知问题驱动)"
    }

    $drivers = driverquery /v /fo csv | ConvertFrom-Csv
    $loadedDrivers = $drivers | Where-Object { $_."Module type" -eq "驱动程序" }

    Write-Host "  已加载驱动总数: $($loadedDrivers.Count)"
    Write-Host ""

    foreach ($drv in $loadedDrivers) {
        $name = Split-Path $_."显示名称" -Leaf -ErrorAction SilentlyContinue
    }

    # 检查已知问题驱动是否在运行
    $runningServices = Get-CimInstance Win32_SystemDriver | Where-Object { $_.State -eq "Running" }
    Write-Host "  运行中的系统驱动: $($runningServices.Count) 个`n"

    foreach ($key in $knownProblemDrivers.Keys) {
        $found = $runningServices | Where-Object { $_.PathName -like "*$key*" }
        if ($found) {
            Write-Host "  [!] $key - $($knownProblemDrivers[$key])" -ForegroundColor Yellow
        }
    }

    # NDU 驱动特别检查
    $ndu = Get-Service Ndu -ErrorAction SilentlyContinue
    if ($ndu -and $ndu.Status -eq "Running") {
        Write-Host ""
        Write-Host "  [!!] Windows 网络数据使用 (Ndu) 服务正在运行" -ForegroundColor Red
        Write-Host "       该服务已知会导致高 DPC 延迟和网络卡顿" -ForegroundColor Red
        Write-Host "       建议禁用: sc config Ndu start=disabled" -ForegroundColor Yellow
    }
}

# ============================================================
# 4. 磁盘性能分析
# ============================================================

function Get-DiskAnalysis {
    Write-Section "磁盘性能分析"

    Write-SubSection "磁盘信息"
    $disks = Get-PhysicalDisk
    foreach ($disk in $disks) {
        $health = $disk.HealthStatus
        $color = if ($health -eq "Healthy") { "Green" } else { "Red" }
        Write-Host "  磁盘 $($disk.DeviceId): $($disk.FriendlyName)" -ForegroundColor White
        Write-Host "    类型: $($disk.MediaType) | 大小: $(Format-Size ($disk.Size)) | 健康状态: " -NoNewline
        Write-Host "$health" -ForegroundColor $color
    }

    Write-SubSection "磁盘响应时间 (实时采样 ${Duration}s)"
    try {
        $diskCounters = @(
            "\PhysicalDisk(*)\Avg. Disk sec/Read",
            "\PhysicalDisk(*)\Avg. Disk sec/Write",
            "\PhysicalDisk(*)\Current Disk Queue Length",
            "\PhysicalDisk(*)\% Disk Time"
        )

        $samples = @()
        for ($i = 0; $i -lt $Duration; $i++) {
            $sample = Get-Counter -Counter $diskCounters -SampleInterval 1 -MaxSamples 1
            $samples += $sample
            Write-Host "." -NoNewline
        }
        Write-Host ""

        foreach ($entry in $samples[0].CounterSamples | Group-Object Path) {
            $path = $entry.Name
            $instance = ($path -split "\\")[-2]
            $counter = ($path -split "\\")[-1]

            $values = $samples | ForEach-Object {
                $_.CounterSamples | Where-Object { $_.Path -eq $path } | Select-Object -ExpandProperty CookedValue
            }
            $avg = ($values | Measure-Object -Average).Average
            $max = ($values | Measure-Object -Maximum).Maximum

            switch ($counter) {
                "avg. disk sec/read" {
                    $avgMs = [math]::Round($avg * 1000, 2)
                    $maxMs = [math]::Round($max * 1000, 2)
                    $icon = Get-StatusIcon $avgMs 10 50
                    Write-Host "  $icon $instance - 平均读取延迟: ${avgMs}ms (最大: ${maxMs}ms)"
                }
                "avg. disk sec/write" {
                    $avgMs = [math]::Round($avg * 1000, 2)
                    $maxMs = [math]::Round($max * 1000, 2)
                    $icon = Get-StatusIcon $avgMs 10 50
                    Write-Host "  $icon $instance - 平均写入延迟: ${avgMs}ms (最大: ${maxMs}ms)"
                }
                "current disk queue length" {
                    $icon = Get-StatusIcon $avg 2 5
                    Write-Host "  $icon $instance - 平均队列长度: $([math]::Round($avg, 2)) (最大: $([math]::Round($max, 2)))"
                }
                "% disk time" {
                    Write-Host "  $instance - 磁盘活跃时间: $([math]::Round($avg, 1))% (最大: $([math]::Round($max, 1))%)"
                }
            }
        }

        # 延迟评估
        Write-Host ""
        Write-Host "  延迟参考标准:" -ForegroundColor Gray
        Write-Host "    SSD: < 1ms 正常, > 10ms 偏高" -ForegroundColor Gray
        Write-Host "    HDD: < 10ms 正常, > 50ms 偏高" -ForegroundColor Gray

    } catch {
        Write-Host "  无法获取磁盘性能计数器: $_" -ForegroundColor Red
    }

    Write-SubSection "卷信息"
    $volumes = Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq "Fixed" }
    foreach ($vol in $volumes) {
        $usedPct = if ($vol.Size -gt 0) {
            [math]::Round(($vol.SizeRemaining / $vol.Size) * 100, 1)
        } else { 0 }
        $remain = 100 - $usedPct
        $color = if ($remain -lt 10) { "Red" } elseif ($remain -lt 20) { "Yellow" } else { "Gray" }
        Write-Host "  $($vol.DriveLetter): $(Format-Size $vol.Size) 总共, $(Format-Size $vol.SizeRemaining) 可用 ($remain% 剩余)" -ForegroundColor $color
    }
}

# ============================================================
# 5. 网络分析
# ============================================================

function Get-NetworkAnalysis {
    Write-Section "网络分析"

    Write-SubSection "网络适配器"
    $adapters = Get-NetAdapter | Where-Object { $_.Status -eq "Up" }
    foreach ($adapter in $adapters) {
        Write-Host "  $($adapter.Name) ($($adapter.InterfaceDescription))"
        Write-Host "    状态: $($adapter.Status) | 速度: $([math]::Round($adapter.LinkSpeed / 1000, 0)) Mbps"
        Write-Host "    MAC: $($adapter.MacAddress)"

        $ip = Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4
        if ($ip) {
            Write-Host "    IPv4: $($ip.IPAddress)"
        }
    }

    Write-SubSection "网络活动进程 Top 10"
    $netProcs = Get-NetTCPConnection -State Established |
        Group-Object OwningProcess |
        Sort-Object Count -Descending |
        Select-Object -First 10

    foreach ($entry in $netProcs) {
        $proc = Get-Process -Id $entry.Name -ErrorAction SilentlyContinue
        $name = if ($proc) { $proc.ProcessName } else { "PID:$($entry.Name)" }
        Write-Host "  $name : $($entry.Count) 个活动连接"
    }

    # DNS 解析延迟测试
    Write-SubSection "DNS 解析延迟"
    $dnsServers = Get-DnsClientServerAddress -AddressFamily IPv4 |
        Where-Object { $_.ServerAddresses } |
        Select-Object -First 5 -Property InterfaceAlias, ServerAddresses

    foreach ($dns in $dnsServers) {
        foreach ($server in $dns.ServerAddresses) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                Resolve-DnsName www.baidu.com -Server $server -ErrorAction Stop | Out-Null
                $sw.Stop()
                $ms = $sw.ElapsedMilliseconds
                $icon = Get-StatusIcon $ms 50 200
                Write-Host "  $icon $($dns.InterfaceAlias) -> $server : ${ms}ms"
            } catch {
                Write-Host "  [!!] $($dns.InterfaceAlias) -> $server : 超时" -ForegroundColor Red
            }
        }
    }
}

# ============================================================
# 6. 系统事件日志分析
# ============================================================

function Get-EventLogAnalysis {
    Write-Section "系统事件日志分析 (最近 24 小时)"

    $startTime = (Get-Date).AddHours(-24)

    Write-SubSection "关键错误事件"
    $errors = Get-WinEvent -FilterHashtable @{
        LogName = 'System'
        Level = 2  # Critical and Error
        StartTime = $startTime
    } -MaxEvents 20 -ErrorAction SilentlyContinue

    if ($errors) {
        $errorGroups = $errors | Group-Object ProviderName | Sort-Object Count -Descending
        foreach ($group in $errorGroups) {
            Write-Host "  $($group.Name): $($group.Count) 个错误" -ForegroundColor Red
            $latest = $group.Group | Sort-Object TimeCreated -Descending | Select-Object -First 1
            Write-Host "    最新: $($latest.TimeCreated.ToString('HH:mm:ss')) - $($latest.Message.Substring(0, [math]::Min(100, $latest.Message.Length)))" -ForegroundColor Gray
        }
    } else {
        Write-Host "  最近 24 小时无系统错误事件" -ForegroundColor Green
    }

    Write-SubSection "警告事件统计"
    $warnings = Get-WinEvent -FilterHashtable @{
        LogName = 'System'
        Level = 3  # Warning
        StartTime = $startTime
    } -MaxEvents 50 -ErrorAction SilentlyContinue

    if ($warnings) {
        $warnGroups = $warnings | Group-Object ProviderName | Sort-Object Count -Descending | Select-Object -First 10
        foreach ($group in $warnGroups) {
            Write-Host "  $($group.Name): $($group.Count) 个警告" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  最近 24 小时无系统警告" -ForegroundColor Green
    }

    # 检查特定卡顿相关事件
    Write-SubSection "卡顿相关事件"

    $lagKeywords = @("hung", "timeout", "responsive", "slow", "delay", "stuck", "freeze")
    $appErrors = Get-WinEvent -FilterHashtable @{
        LogName = @('System', 'Application')
        Level = 2, 3
        StartTime = $startTime
    } -MaxEvents 100 -ErrorAction SilentlyContinue

    $lagEvents = $appErrors | Where-Object {
        $msg = $_.Message
        if ($msg) {
            ($lagKeywords | Where-Object { $msg -match $_ }).Count -gt 0
        }
    }

    if ($lagEvents) {
        foreach ($evt in $lagEvents | Select-Object -First 10) {
            Write-Host "  [!] $($evt.TimeCreated.ToString('HH:mm:ss')) [$($evt.ProviderName)]" -ForegroundColor Yellow
            Write-Host "      $($evt.Message.Substring(0, [math]::Min(120, $evt.Message.Length)))" -ForegroundColor Gray
        }
    } else {
        Write-Host "  未发现明显的卡顿相关事件" -ForegroundColor Green
    }
}

# ============================================================
# 7. 启动项和服务分析
# ============================================================

function Get-StartupAnalysis {
    Write-Section "启动项和服务分析"

    Write-SubSection "开机启动项"
    $startupItems = Get-CimInstance Win32_StartupCommand
    $startupPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run",
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
    )

    foreach ($item in $startupItems) {
        Write-Host "  $($item.Name): $($item.Command)" -ForegroundColor Gray
    }

    foreach ($path in $startupPaths) {
        if (Test-Path $path) {
            Get-ItemProperty $path -ErrorAction SilentlyContinue |
                Get-Member -MemberType NoteProperty -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notmatch "^PS" } |
                ForEach-Object {
                    $val = (Get-ItemProperty $path).($_.Name)
                    if ($val) {
                        Write-Host "  [$($path -replace '.*\\','')] $($_.Name) = $val" -ForegroundColor Gray
                    }
                }
        }
    }

    Write-SubSection "非 Microsoft 自动启动服务"
    $autoServices = Get-CimInstance Win32_Service |
        Where-Object { $_.StartMode -eq "Auto" -and $_.State -eq "Running" }

    $msServices = $autoServices | Where-Object {
        $_.PathName -like "*Microsoft*" -or $_.PathName -like "*Windows*"
    }
    $thirdParty = $autoServices | Where-Object {
        $_.PathName -notlike "*Microsoft*" -and $_.PathName -notlike "*Windows*" -and $_.PathName -notlike "*system32*"
    }

    Write-Host "  Microsoft 服务: $($msServices.Count) 个"
    Write-Host "  第三方服务: $($thirdParty.Count) 个`n"

    foreach ($svc in $thirdParty | Sort-Object Name) {
        $path = $svc.PathName -replace '"', ''
        Write-Host "  $($svc.DisplayName)" -ForegroundColor White
        Write-Host "    名称: $($svc.Name) | 路径: $($path.Substring(0, [math]::Min(80, $path.Length)))" -ForegroundColor Gray
    }
}

# ============================================================
# 8. 实时性能监控
# ============================================================

function Start-PerformanceMonitor {
    param([int]$Seconds = $Duration)

    Write-Section "实时性能监控 (${Seconds}s 采样)"

    $cpuSamples = @()
    $memSamples = @()

    $counters = @(
        "\Processor Information(_Total)\% Processor Time",
        "\Memory\Available MBytes",
        "\Memory\Pages/sec",
        "\System\Context Switches/sec"
    )

    Write-Host "  采样中" -NoNewline

    for ($i = 0; $i -lt $Seconds; $i++) {
        try {
            $sample = Get-Counter -Counter $counters -SampleInterval 1 -MaxSamples 1 -ErrorAction Stop
            foreach ($cs in $sample.CounterSamples) {
                $name = ($cs.Path -split "\\")[-1]
                $val = [math]::Round($cs.CookedValue, 1)

                switch -wildcard ($cs.Path) {
                    "*Processor Time*" {
                        $cpuSamples += $val
                        if ($val -gt 80) { Write-Host "!" -ForegroundColor Red -NoNewline }
                        elseif ($val -gt 50) { Write-Host "." -ForegroundColor Yellow -NoNewline }
                        else { Write-Host "." -ForegroundColor Green -NoNewline }
                    }
                    "*Available MBytes*" { $memSamples += $val }
                }
            }
        } catch {
            Write-Host "x" -ForegroundColor Red -NoNewline
        }
    }

    Write-Host ""

    if ($cpuSamples.Count -gt 0) {
        $cpuAvg = ($cpuSamples | Measure-Object -Average).Average
        $cpuMax = ($cpuSamples | Measure-Object -Maximum).Maximum
        $cpuMin = ($cpuSamples | Measure-Object -Minimum).Minimum

        Write-Host "`n  CPU 使用率:" -NoNewline
        Format-Percent $cpuAvg
        Write-Host " (平均)"
        Write-Host "    范围: $([math]::Round($cpuMin,1))% ~ $([math]::Round($cpuMax,1))%"

        $highCpuSamples = ($cpuSamples | Where-Object { $_ -gt 80 }).Count
        if ($highCpuSamples -gt 0) {
            Write-Host "    [!] CPU 超过 80% 的采样: $highCpuSamples 次 ($([math]::Round($highCpuSamples/$cpuSamples.Count*100,1))%)" -ForegroundColor Yellow
        }
    }

    if ($memSamples.Count -gt 0) {
        $memAvg = ($memSamples | Measure-Object -Average).Average
        $memMin = ($memSamples | Measure-Object -Minimum).Minimum
        Write-Host "`n  可用内存: $([math]::Round($memAvg)) MB (最低: $([math]::Round($memMin)) MB)"
        if ($memMin -lt 500) {
            Write-Host "    [!!] 可用内存过低！可能导致频繁换页" -ForegroundColor Red
        } elseif ($memMin -lt 1000) {
            Write-Host "    [!] 可用内存偏低，建议关闭部分程序" -ForegroundColor Yellow
        }
    }
}

# ============================================================
# 9. 温度和电源分析
# ============================================================

function Get-ThermalInfo {
    Write-Section "温度和电源状态"

    Write-SubSection "处理器温度"
    try {
        $temp = Get-CimInstance MSAcpi_ThermalZoneTemperature -Namespace "root/wmi" -ErrorAction Stop
        foreach ($t in $temp) {
            $celsius = ($t.CurrentTemperature - 2732) / 10
            $icon = Get-StatusIcon $celsius 70 85
            $color = if ($celsius -gt 85) { "Red" } elseif ($celsius -gt 70) { "Yellow" } else { "Green" }
            Write-Host "  $icon $($t.InstanceName): $celsius °C" -ForegroundColor $color
        }
    } catch {
        Write-Host "  无法读取温度 (需要管理员权限或硬件不支持 WMI 温度查询)" -ForegroundColor Yellow
        Write-Host "  建议: 使用 HWMonitor 或 CoreTemp 获取详细温度信息" -ForegroundColor Gray
    }

    Write-SubSection "CPU 频率监控 (3s 采样)"
    try {
        $freqSamples = @()
        for ($i = 0; $i -lt 3; $i++) {
            $freq = Get-CimInstance Win32_Processor | Select-Object -ExpandProperty CurrentClockSpeed
            $freqSamples += $freq
            Start-Sleep -Milliseconds 800
        }
        $avgFreq = ($freqSamples | Measure-Object -Average).Average
        $cpu = Get-CimInstance Win32_Processor
        $ratio = [math]::Round(($avgFreq / $cpu.MaxClockSpeed) * 100, 1)
        Write-Host "  当前频率: $avgFreq MHz / 最大: $($cpu.MaxClockSpeed) MHz ($ratio%)"

        if ($ratio -lt 60) {
            Write-Host "  [!] CPU 频率偏低，可能是温度过高降频或电源方案限制" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "  无法获取频率信息" -ForegroundColor Red
    }
}

# ============================================================
# 10. 综合诊断建议
# ============================================================

function Get-DiagnosticSummary {
    Write-Section "诊断总结和建议"

    $issues = @()

    # 内存检查
    $os = Get-CimInstance Win32_OperatingSystem
    $memPct = (($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize) * 100
    if ($memPct -gt 85) {
        $issues += "[内存] 内存使用率 $([math]::Round($memPct,1))%，建议增加物理内存或减少后台程序"
    }

    # 磁盘空间检查
    Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq "Fixed" } | ForEach-Object {
        $pctFree = ($_.SizeRemaining / $_.Size) * 100
        if ($pctFree -lt 10) {
            $issues += "[磁盘] $($_.DriveLetter): 盘剩余空间不足 10%，可能影响性能"
        }
    }

    # 启动时间检查
    $bootTime = $os.ConvertToDateTime($os.LastBootUpTime)
    $uptime = (Get-Date) - $bootTime
    if ($uptime.Days -gt 30) {
        $issues += "[系统] 系统已运行 $($uptime.Days) 天未重启，建议定期重启"
    }

    # 第三方服务过多
    $thirdPartySvc = (Get-CimInstance Win32_Service |
        Where-Object { $_.StartMode -eq "Auto" -and $_.State -eq "Running" -and
            $_.PathName -notlike "*Microsoft*" -and $_.PathName -notlike "*Windows*" -and
            $_.PathName -notlike "*system32*" }).Count
    if ($thirdPartySvc -gt 20) {
        $issues += "[启动] 第三方自动启动服务较多 ($thirdPartySvc 个)，建议优化启动项"
    }

    # NDU 检查
    $ndu = Get-Service Ndu -ErrorAction SilentlyContinue
    if ($ndu -and $ndu.Status -eq "Running") {
        $issues += "[网络] NDU (网络数据使用) 服务运行中，已知会导致网络卡顿，建议禁用"
    }

    # 电源方案
    $powerScheme = powercfg /getactivescheme
    if ($powerScheme -notmatch "高性能" -and $powerScheme -notmatch "High performance") {
        $issues += "[电源] 当前非高性能电源方案，可能限制 CPU 性能"
    }

    if ($issues.Count -gt 0) {
        Write-Host "`n  发现 $($issues.Count) 个潜在问题:`n" -ForegroundColor Yellow
        $i = 1
        foreach ($issue in $issues) {
            Write-Host "  $i. $issue" -ForegroundColor White
            Write-Host ""
            $i++
        }
    } else {
        Write-Host "`n  未发现明显的系统问题" -ForegroundColor Green
    }

    Write-Host "  通用建议:" -ForegroundColor Cyan
    Write-Host "    1. 保持系统更新 (Windows Update + 驱动更新)"
    Write-Host "    2. 定期重启计算机 (建议每周一次)"
    Write-Host "    3. 使用 SSD 作为系统盘"
    Write-Host "    4. 确保至少有 20% 的磁盘剩余空间"
    Write-Host "    5. 安装可靠的杀毒软件并定期扫描"
    Write-Host "    6. 使用高性能电源方案获得最佳响应速度"
}

# ============================================================
# 主程序
# ============================================================

# ============================================================
# 日志记录
# ============================================================

if ($LogPath -eq "") {
    $LogPath = Join-Path $PSScriptRoot "..\logs\diagnostic\diagnostic_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
}
Start-Transcript -Path $LogPath -Force -IncludeInvocationHeader | Out-Null

Clear-Host
Write-Host @"

  ╔══════════════════════════════════════════════════════╗
  ║       Windows 系统卡顿诊断工具 v1.0                  ║
  ║       Comprehensive System Diagnostic Tool           ║
  ╚══════════════════════════════════════════════════════╝

  诊断时间: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
  采样时长: ${Duration}秒
  管理员权限: $(if ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole("Administrators")) { "是" } else { "否 (部分功能受限)" })

"@ -ForegroundColor White

$totalStopwatch = [System.Diagnostics.Stopwatch]::StartNew()

# 依次执行各项检查
Get-SystemInfo
Get-TopProcesses

if (-not $NoMonitor) {
    Start-PerformanceMonitor -Seconds $Duration
} else {
    Write-Host "`n  跳过性能监控 (-NoMonitor)" -ForegroundColor Gray
}

Get-DpcLatencyInfo
Get-DiskAnalysis
Get-NetworkAnalysis
Get-EventLogAnalysis
Get-StartupAnalysis
Get-ThermalInfo
Get-DiagnosticSummary

$totalStopwatch.Stop()

Write-Host "`n$('='*60)" -ForegroundColor Cyan
Write-Host "  诊断完成！总耗时: $($totalStopwatch.Elapsed.ToString('mm\:ss'))" -ForegroundColor Green
Write-Host "$('='*60)`n" -ForegroundColor Cyan

# 停止日志记录
Stop-Transcript | Out-Null
Write-Host "  日志已保存到: $LogPath" -ForegroundColor Green
Write-Host "  你可以直接把日志文件内容发给我分析`n" -ForegroundColor Gray
