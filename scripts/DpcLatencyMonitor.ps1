#Requires -RunAsAdministrator
<#
.SYNOPSIS
    DPC / 网络延迟实时监控工具
.DESCRIPTION
    专门诊断"一上网就卡死"问题，实时监控 DPC 延迟、中断时间、
    网络栈驱动活动，精确定位卡死时的罪魁祸首。
.EXAMPLE
    .\DpcLatencyMonitor.ps1
    .\DpcLatencyMonitor.ps1 -Duration 30
#>

param(
    [int]$Duration = 20,
    [string]$LogPath = ""
)

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if ($LogPath -eq "") {
    $LogPath = Join-Path $PSScriptRoot "..\logs\dpc\dpc_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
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

function Get-DriverFile($driverName) {
    $sysFiles = Get-ChildItem "C:\Windows\System32\drivers\${driverName}" -ErrorAction SilentlyContinue
    if ($sysFiles) {
        return $sysFiles[0]
    }
    $fileinfo = Get-ChildItem "C:\Windows\System32\DriverStore\FileRepository\*\${driverName}" -Recurse -ErrorAction SilentlyContinue
    if ($fileinfo) { return $fileinfo[0] }
    return $null
}

# ============================================================
# 1. 网络栈驱动详细分析
# ============================================================

Write-Host @"

  ╔══════════════════════════════════════════════════════╗
  ║     DPC / 网络延迟实时监控工具 v1.0                   ║
  ╚══════════════════════════════════════════════════════╝

  监控时长: ${Duration}s
  时间: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')

"@ -ForegroundColor White

Write-Header "网络栈驱动详细分析"

$networkDrivers = @{
    "ndis.sys"       = "NDIS 网络驱动接口"
    "tcpip.sys"      = "TCP/IP 协议栈"
    "netio.sys"      = "网络 I/O 子系统"
    "ndu.sys"        = "网络数据使用监控"
    "wfplwfs.sys"    = "WFP 平台层"
    "Http.sys"       = "HTTP 协议栈"
    "mqac.sys"       = "消息队列"
    "rvsexml.sys"    = "远程差分压缩"
    "peauth.sys"     = "音频保护环境"
}

# Wi-Fi / 以太网驱动
$wifiDrivers = @(
    "Netwtw*.sys",   # Intel Wi-Fi
    "rt640x64.sys",  # Realtek Ethernet
    "rtelne64.sys",  # Realtek Ethernet
    "e2f*.sys",      # Realtek
    "k57nd60a.sys",  # Broadcom
    "bxvbda.sys"    # Broadcom
)

# VPN / 虚拟网卡驱动
$vpnDrivers = @{
    "OrayBoxVpnEnt.sys"  = "花生壳企业 VPN"
    "tunnel.sys"         = "Windows 隧道驱动"
    "rasl2tp.sys"        = "L2TP VPN"
    "raspptp.sys"        = "PPTP VPN"
    "rasasync.sys"       = "异步网络"
    "wanarp.sys"         = "WAN ARP"
    "ndiswan.sys"        = "NDIS WAN"
    "pvpnent.sys"        = "花生壳 VPN 内核"
    "HskDDNS.sys"        = "花生壳 DDNS"
    "taphss.sys"         = "Tap 虚拟网卡"
    "tap0901.sys"        = "OpenVPN Tap"
    "wintun.sys"         = "WireGuard/Wintun"
    "ClashTUN.sys"       = "Clash TUN"
    "mihomo.sys"         = "Mihomo TUN"
}

Write-Host "`n  [网络核心驱动]" -ForegroundColor Yellow
foreach ($name in $networkDrivers.Keys) {
    $file = Get-DriverFile $name
    $loaded = $false
    try {
        $loaded = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($name -replace '\.sys$','')" -ErrorAction SilentlyContinue).Start -ne $null
    } catch {}

    if ($file) {
        $ver = $file.VersionInfo.FileVersion
        $size = [math]::Round($file.Length / 1KB)
        Write-Host "  [已安装] $name v$ver ($size KB) - $($networkDrivers[$name])" -ForegroundColor Gray
    }
    # 检查 NDU 特殊状态
    if ($name -eq "ndu.sys") {
        $nduSvc = Get-Service Ndu -ErrorAction SilentlyContinue
        $nduStatus = if ($nduSvc) { $nduSvc.Status } else { "未找到" }
        $nduStart = if ($nduSvc) { $nduSvc.StartType } else { "N/A" }
        $color = if ($nduStatus -eq "Running") { "Red" } elseif ($nduStart -eq "Disabled") { "Green" } else { "Yellow" }
        Write-Host "           NDU 服务状态: $nduStatus (启动类型: $nduStart)" -ForegroundColor $color
    }
}

Write-Host "`n  [VPN / 虚拟网卡驱动]" -ForegroundColor Yellow
foreach ($name in $vpnDrivers.Keys) {
    $file = Get-DriverFile $name
    if ($file) {
        $ver = $file.VersionInfo.FileVersion
        $size = [math]::Round($file.Length / 1KB)
        Write-Host "  [已安装] $name v$ver ($size KB) - $($vpnDrivers[$name])" -ForegroundColor Yellow
    }
}

# 检查所有活跃虚拟网卡
Write-Host "`n  [活跃网络适配器 (含虚拟)]" -ForegroundColor Yellow
$adapters = Get-NetAdapter | Sort-Object InterfaceIndex
foreach ($a in $adapters) {
    $driver = $a | Select-Object DriverFileName, DriverVersion, DriverDate, DriverDescription
    $icon = if ($a.InterfaceDescription -match "Virtual|Tunnel|VPN|Loopback|Oray|Clash") { "[虚拟]" } else { "[物理]" }
    $color = if ($a.Status -eq "Up") { "Green" } else { "DarkGray" }
    Write-Host "  $icon $($a.Name) | $($a.InterfaceDescription) | 状态: $($a.Status)" -ForegroundColor $color
    Write-Host "         驱动: $($driver.DriverFileName) v$($driver.DriverVersion)" -ForegroundColor DarkGray
}

# ============================================================
# 2. 花生壳 / Oray 服务状态
# ============================================================

Write-Header "Oray (花生壳) 相关服务状态"

$orayServices = @(
    "PgyVPNEntService",
    "HskFileService",
    "AweSunService",
    "NewPeanuthull"
)

$orayDisplayNames = @{
    "PgyVPNEntService" = "花生壳企业 VPN 服务"
    "HskFileService"   = "花生壳文件服务"
    "AweSunService"    = "向日葵远程控制"
    "NewPeanuthull"    = "花生壳 DDNS"
}

foreach ($svcName in $orayServices) {
    $svc = Get-Service $svcName -ErrorAction SilentlyContinue
    if ($svc) {
        $color = if ($svc.Status -eq "Running") { "Red" } elseif ($svc.Status -eq "Stopped") { "Green" } else { "Yellow" }
        $display = if ($orayDisplayNames[$svcName]) { $orayDisplayNames[$svcName] } else { $svc.DisplayName }
        Write-Host "  $svcName ($display)" -ForegroundColor White
        Write-Host "    状态: " -NoNewline; Write-Host "$($svc.Status)" -ForegroundColor $color
        Write-Host "    启动类型: $($svc.StartType)" -ForegroundColor Gray

        # 检查最近事件
        $events = Get-WinEvent -FilterHashtable @{
            LogName = 'System'
            ProviderName = 'Service Control Manager'
            StartTime = (Get-Date).AddHours(-24)
        } -MaxEvents 200 -ErrorAction SilentlyContinue |
            Where-Object { $_.Message -like "*$svcName*" }

        if ($events) {
            $timeouts = $events | Where-Object { $_.Message -match "timeout|timed out|超时" }
            $crashes = $events | Where-Object { $_.Message -match "terminated unexpectedly|unexpectedly" }
            Write-Host "    最近24h: $($events.Count) 个事件" -ForegroundColor Gray
            if ($timeouts) { Write-Host "    [!] 超时事件: $($timeouts.Count) 次" -ForegroundColor Red }
            if ($crashes) { Write-Host "    [!] 崩溃事件: $($crashes.Count) 次" -ForegroundColor Red }
        }
    }
}

# ============================================================
# 3. 实时 DPC / 中断 / 网络延迟监控
# ============================================================

Write-Header "实时 DPC 监控 (${Duration}s)"

$dpcCounters = @(
    "\Processor(0)\% DPC Time",
    "\Processor(1)\% DPC Time",
    "\Processor(2)\% DPC Time",
    "\Processor(3)\% DPC Time",
    "\Processor(_Total)\% DPC Time",
    "\Processor(_Total)\% Interrupt Time",
    "\Processor(_Total)\% DPC Time",
    "\Network Interface(*)\Bytes Received/sec",
    "\Network Interface(*)\Bytes Sent/sec",
    "\Network Interface(*)\Current Bandwidth",
    "\TCPv4\Segments Received/sec",
    "\TCPv4\Segments Sent/sec"
)

# 先做一次预采样确认计数器可用
Write-Host "  初始化计数器..." -ForegroundColor Gray
$testSample = Get-Counter -Counter "\Processor(_Total)\% DPC Time" -SampleInterval 1 -MaxSamples 1 -ErrorAction SilentlyContinue
if (-not $testSample) {
    Write-Host "  [!] 无法读取性能计数器，尝试重建..." -ForegroundColor Red
    lodctr /r 2>$null
    Start-Sleep 2
}

Write-Host "  监控中 (请在此期间正常使用网络触发卡顿):`n" -ForegroundColor White
Write-Host "  $('时间'.PadRight(12)) $('DPC%'.PadLeft(6)) $('中断%'.PadLeft(6)) $('DPC评级'.PadLeft(8)) $('网络接收'.PadLeft(12)) $('网络发送'.PadLeft(12))  警告" -ForegroundColor Gray
Write-Host "  $('─'*85)" -ForegroundColor DarkGray

$results = @()
$maxDpc = 0
$maxInterrupt = 0
$spikeCount = 0

for ($i = 0; $i -lt $Duration; $i++) {
    $sample = Get-Counter -Counter $dpcCounters -SampleInterval 1 -MaxSamples 1 -ErrorAction SilentlyContinue

    $dpcTime = 0; $interruptTime = 0; $netRecv = 0; $netSent = 0

    if ($sample) {
        foreach ($cs in $sample.CounterSamples) {
            $val = $cs.CookedValue
            switch -wildcard ($cs.Path) {
                "*Processor(_Total)*DPC Time*" { $dpcTime = [math]::Round($val, 2) }
                "*Processor(_Total)*Interrupt Time*" { $interruptTime = [math]::Round($val, 2) }
                "*Network Interface*Bytes Received*" { $netRecv += $val }
                "*Network Interface*Bytes Sent*" { $netSent += $val }
            }
        }
    }

    # 评级
    $rating = if ($dpcTime -gt 10) { "严重!" } elseif ($dpcTime -gt 5) { "偏高" } elseif ($dpcTime -gt 2) { "注意" } else { "正常" }
    $ratingColor = if ($dpcTime -gt 10) { "Red" } elseif ($dpcTime -gt 5) { "Yellow" } elseif ($dpcTime -gt 2) { "DarkYellow" } else { "Green" }

    # 格式化网络速度
    function Fmt-Speed($bps) {
        if ($bps -ge 1MB) { "{0,8:N1} MB/s" -f ($bps / 1MB) }
        elseif ($bps -ge 1KB) { "{0,8:N1} KB/s" -f ($bps / 1KB) }
        else { "{0,8:N0}  B/s" -f $bps }
    }

    $time = Get-Date -Format "HH:mm:ss"
    $warning = ""

    if ($dpcTime -gt 5) {
        $spikeCount++
        $warning = "← DPC 过高!"
    }
    if ($interruptTime -gt 5) {
        $warning += " 中断过高!"
    }

    Write-Host "  $($time.PadRight(12)) " -NoNewline
    Write-Host ("{0,6}" -f $dpcTime) -ForegroundColor $ratingColor -NoNewline
    Write-Host ("{0,6}" -f $interruptTime) -ForegroundColor $(if ($interruptTime -gt 5) { "Red" } else { "Gray" }) -NoNewline
    Write-Host "  " -NoNewline
    Write-Host ("{0,-8}" -f $rating) -ForegroundColor $ratingColor -NoNewline
    Write-Host ("{0,12}" -f (Fmt-Speed $netRecv)) -ForegroundColor Cyan -NoNewline
    Write-Host ("{0,12}" -f (Fmt-Speed $netSent)) -ForegroundColor DarkCyan -NoNewline

    if ($warning) { Write-Host "  $warning" -ForegroundColor Red } else { Write-Host "" }

    if ($dpcTime -gt $maxDpc) { $maxDpc = $dpcTime }
    if ($interruptTime -gt $maxInterrupt) { $maxInterrupt = $interruptTime }

    $results += [PSCustomObject]@{
        Time = $time
        DPC = $dpcTime
        Interrupt = $interruptTime
        NetRecv = $netRecv
        NetSent = $netSent
    }
}

# ============================================================
# 4. 采样统计
# ============================================================

Write-Host "`n  $('─'*85)" -ForegroundColor DarkGray
Write-Header "DPC 采样统计"

if ($results.Count -gt 0) {
    $dpcAvg = [math]::Round(($results | Measure-Object DPC -Average).Average, 2)
    $dpcMax = [math]::Round(($results | Measure-Object DPC -Maximum).Maximum, 2)
    $intAvg = [math]::Round(($results | Measure-Object Interrupt -Average).Average, 2)

    Write-Host "  DPC 平均: ${dpcAvg}%  |  DPC 最高: ${dpcMax}%  |  DPC 尖峰次数(>5%): $spikeCount"
    Write-Host "  中断平均: ${intAvg}%  |  中断最高: ${maxInterrupt}%"

    Write-Host "`n  DPC 延迟评级标准:" -ForegroundColor Gray
    Write-Host "    < 1%   : 非常好"
    Write-Host "    1-2%   : 正常"
    Write-Host "    2-5%   : 轻微偏高，可能偶尔卡顿"
    Write-Host "    5-10%  : 偏高，会感受到卡顿"
    Write-Host "    > 10%  : 严重！需要排查驱动"

    # 检测 DPC 和网络流量的关联性
    Write-Host "`n  DPC 与网络活动关联分析:" -ForegroundColor Yellow
    $highDpcResults = $results | Where-Object { $_.DPC -gt 2 }
    if ($highDpcResults.Count -gt 0) {
        $avgRecvNormal = ($results | Where-Object { $_.DPC -le 2 } | Measure-Object NetRecv -Average).Average
        $avgRecvHigh = ($highDpcResults | Measure-Object NetRecv -Average).Average

        if ($avgRecvNormal -gt 0 -and $avgRecvHigh -gt $avgRecvNormal * 2) {
            Write-Host "  [!] DPC 高峰时网络流量明显更大 (正常: $([math]::Round($avgRecvNormal/1KB))KB/s vs 高DPC: $([math]::Round($avgRecvHigh/1KB))KB/s)" -ForegroundColor Red
            Write-Host "      → 确认: DPC 问题与网络活动相关，是网络驱动/VPN导致" -ForegroundColor Red
        } elseif ($highDpcResults.Count -gt 0) {
            Write-Host "  DPC 高峰 ${avgRecvHigh} vs 正常 ${avgRecvNormal}" -ForegroundColor Yellow
            Write-Host "  DPC 尖峰不一定和网络流量正相关，可能是其他驱动问题" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  采样期间 DPC 未出现尖峰 (都 < 2%)" -ForegroundColor Green
        Write-Host "  建议: 在出现网络卡顿时重新运行此脚本" -ForegroundColor Gray
    }
}

# ============================================================
# 5. 代理/VPN 工具冲突检测
# ============================================================

Write-Header "代理 / VPN / 远程工具冲突检测"

$conflictApps = @(
    @{ Name = "verge-mihomo";     Desc = "Clash Verge (Mihomo 内核)";  Type = "代理" },
    @{ Name = "mihomo";           Desc = "Mihomo 代理内核";           Type = "代理" },
    @{ Name = "Clash for Windows"; Desc = "Clash for Windows";        Type = "代理" },
    @{ Name = "warp";             Desc = "Cloudflare WARP";           Type = "代理/VPN" },
    @{ Name = "PgyVPNEntService";  Desc = "花生壳企业 VPN";           Type = "VPN" },
    @{ Name = "AweSunService";    Desc = "向日葵远程控制";            Type = "远程" },
    @{ Name = "ToDesk_Service";   Desc = "ToDesk 远程控制";           Type = "远程" },
    @{ Name = "RustDesk";         Desc = "RustDesk 远程控制";         Type = "远程" }
)

$runningGroups = @{}
foreach ($app in $conflictApps) {
    $proc = Get-Process -Name ($app.Name -replace '[^a-zA-Z0-9_-]','*') -ErrorAction SilentlyContinue
    $svc = Get-Service ($app.Name -replace '_.*','') -ErrorAction SilentlyContinue
    if ($proc -or ($svc -and $svc.Status -eq "Running")) {
        if (-not $runningGroups[$app.Type]) { $runningGroups[$app.Type] = @() }
        $runningGroups[$app.Type] += $app.Desc
    }
}

Write-Host ""
$proxyRunning = $runningGroups["代理"]
$vpnRunning = $runningGroups["VPN"]
$remoteRunning = $runningGroups["远程"]

if ($proxyRunning) {
    Write-Host "  代理工具 (同时运行 $($proxyRunning.Count) 个):" -ForegroundColor Yellow
    foreach ($p in $proxyRunning) { Write-Host "    - $p" -ForegroundColor Red }
}
if ($vpnRunning) {
    Write-Host "  VPN (同时运行 $($vpnRunning.Count) 个):" -ForegroundColor Yellow
    foreach ($v in $vpnRunning) { Write-Host "    - $v" -ForegroundColor Red }
}
if ($remoteRunning) {
    Write-Host "  远程控制 (同时运行 $($remoteRunning.Count) 个):" -ForegroundColor Yellow
    foreach ($r in $remoteRunning) { Write-Host "    - $r" -ForegroundColor Yellow }
}

$totalNetwork = ($proxyRunning.Count + $vpnRunning.Count + $remoteRunning.Count)
if ($totalNetwork -gt 2) {
    Write-Host "`n  [!!] 同时运行 $totalNetwork 个网络代理/VPN/远程工具！" -ForegroundColor Red
    Write-Host "      这些工具都会创建虚拟网卡、Hook 网络协议栈" -ForegroundColor Red
    Write-Host "      多个同时运行会叠加 DPC 延迟，导致网络卡死" -ForegroundColor Red
}

# ============================================================
# 6. 一键修复建议
# ============================================================

Write-Header "诊断结论和修复建议"

$actions = @()

# 检查 NDU
$ndu = Get-Service Ndu -ErrorAction SilentlyContinue
if ($ndu -and $ndu.Status -eq "Running") {
    $actions += "[紧急] NDU 服务仍在运行! 执行: sc.exe config Ndu start=disabled; 然后重启"
}

# 检查花生壳 VPN
$pgySvc = Get-Service PgyVPNEntService -ErrorAction SilentlyContinue
if ($pgySvc -and $pgySvc.Status -eq "Running") {
    $actions += "[紧急] 花生壳企业 VPN 频繁超时! 执行: sc.exe stop PgyVPNEntService; sc.exe config PgyVPNEntService start=disabled"
} elseif ($pgySvc -and $pgySvc.StartType -ne "Disabled") {
    $actions += "[建议] 花生壳 VPN 启动类型为 $($pgySvc.StartType)，建议禁用: sc.exe config PgyVPNEntService start=disabled"
}

# 检查多个代理
$proxyCount = 0
if (Get-Process -Name "verge-mihomo","mihomo" -ErrorAction SilentlyContinue) { $proxyCount++ }
if (Get-Process -Name "warp" -ErrorAction SilentlyContinue) { $proxyCount++ }
if (Get-Process -Name "Clash*" -ErrorAction SilentlyContinue) { $proxyCount++ }
if ($proxyCount -gt 1) {
    $actions += "[建议] 同时运行 $proxyCount 个代理工具，建议只保留一个"
}

# 远程控制重复
$remoteCount = 0
if (Get-Service AweSunService -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Running" }) { $remoteCount++ }
if (Get-Service ToDesk_Service -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Running" }) { $remoteCount++ }
if (Get-Service RustDesk -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "Running" }) { $remoteCount++ }
if ($remoteCount -gt 1) {
    $actions += "[建议] 同时运行 $remoteCount 个远程控制服务，建议只保留一个"
}

# DNS
if ($dpcMax -gt 5 -and $results.Count -gt 0) {
    $actions += "[建议] DPC 偏高，重置网络栈: netsh winsock reset; netsh int ip reset; ipconfig /flushdns"
}

# 电源
$powerPlan = powercfg /getactivescheme
if ($powerPlan -notmatch "高性能" -and $powerPlan -notmatch "High performance") {
    $actions += "[建议] 改为高性能电源方案: powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
}

if ($actions.Count -gt 0) {
    Write-Host "`n  待执行操作:`n" -ForegroundColor Yellow
    $i = 1
    foreach ($a in $actions) {
        Write-Host "  $i. $a`n"
        $i++
    }
} else {
    Write-Host "`n  未发现明显问题" -ForegroundColor Green
}

Write-Host "`n$('='*60)" -ForegroundColor Cyan
Write-Host "  监控完成" -ForegroundColor Green
Write-Host "$('='*60)`n" -ForegroundColor Cyan

Stop-Transcript | Out-Null
Write-Host "  日志已保存到: $LogPath" -ForegroundColor Green
Write-Host "  把日志发给我分析`n" -ForegroundColor Gray
