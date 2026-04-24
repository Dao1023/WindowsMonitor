#Requires -RunAsAdministrator
<#
.SYNOPSIS
    网络栈深度诊断 - 定位 tcpip.sys DPC 偏高根因
.DESCRIPTION
    检查 WFP 注入驱动、NDIS 过滤器、RSS 配置、TCP 参数、代理工具等
    这些是导致 tcpip.sys DPC 飙升的常见原因。
.USAGE
    .\NetworkStackDiag.ps1
#>

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$outDir = Join-Path $PSScriptRoot "..\logs\network_diag"
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
$logFile = Join-Path $outDir "netdiag_${ts}.txt"

Start-Transcript -Path $logFile -Force -IncludeInvocationHeader | Out-Null

function Write-Section($text) {
    Write-Host "`n$('='*60)" -ForegroundColor Cyan
    Write-Host "  $text" -ForegroundColor Cyan
    Write-Host "$('='*60)" -ForegroundColor Cyan
}

# ============================================================
# 1. WFP (Windows Filtering Platform) Callout 驱动
#    这是隐藏的罪魁祸首，代理/安全软件会注册 WFP callout
#    每个 TCP/UDP 包都要经过这些 callout，慢的 callout 会拖垮 tcpip.sys
# ============================================================

Write-Section "1. WFP Callout 驱动 (网络过滤注入点)"

# 通过 netsh wfp 获取
$wfpDir = Join-Path $outDir "wfp_${ts}"
Write-Host "  导出 WFP 状态到 $wfpDir ..." -ForegroundColor Gray
netsh wfp show state filedir="$wfpDir" 2>&1 | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }

# 解析 WFP callout 的提供者
$captureFile = Get-ChildItem "$wfpDir\wfpdiag*.cab" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($captureFile) {
    Write-Host "  WFP cab 文件: $($captureFile.Name)" -ForegroundColor Gray
}

# 列出已知的 WFP 注册者 (通过驱动签名和文件属性)
Write-Host "`n  [WFP 相关驱动/模块检测]" -ForegroundColor Yellow

$wfpSuspects = @(
    @{ Name = "WdFilter.sys";  Desc = "Windows Defender 文件过滤" },
    @{ Name = "WdBoot.sys";    Desc = "Windows Defender 启动驱动" },
    @{ Name = "mbam.sys";      Desc = "Malwarebytes" },
    @{ Name = "tmact.sys";     Desc = "Trend Micro" },
    @{ Name = "ssf.sys";       Desc = "360 安全卫士" },
    @{ Name = "TsFltMgr.sys";  Desc = "QQ 电脑管家" },
    @{ Name = "kwfp.sys";      Desc = "金山毒霸" },
    @{ Name = "SnapDVC.sys";   Desc = "Snap/分包加速" },
    @{ Name = "HttpProxy.sys"; Desc = "HTTP 代理驱动" },
    @{ Name = "tunnel.sys";    Desc = "隧道驱动" },
    @{ Name = "wfplwfs.sys";   Desc = "WFP 平台层" }
)

foreach ($s in $wfpSuspects) {
    $found = Get-ChildItem "C:\Windows\System32\drivers\$($s.Name)" -ErrorAction SilentlyContinue
    if ($found) {
        $ver = $found.VersionInfo.FileVersion
        $loaded = try { [System.IO.File]::Open($found.FullName, 'Open', 'Read', 'Read') -ne $null } catch { $false }
        Write-Host "    [已安装] $($s.Name) v$ver - $($s.Desc)" -ForegroundColor Yellow
    }
}

# ============================================================
# 2. NDIS 过滤器驱动
#    代理工具/VPN 会安装 NDIS filter，直接在网络栈中间
# ============================================================

Write-Section "2. NDIS 过滤器驱动"

# 方法1: 通过注册表
$ndisFilters = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4D36E972-E325-11CE-BFC1-08002BE10318}" -ErrorAction SilentlyContinue

$filterDrivers = @()
$ndisRegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Network\{4D36E974-E325-11CE-BFC1-08002BE10318}"
if (Test-Path $ndisRegPath) {
    $filterEntries = Get-ChildItem $ndisRegPath -ErrorAction SilentlyContinue
    foreach ($entry in $filterEntries) {
        $name = (Get-ItemProperty "$($entry.PSPath)\Connection" -ErrorAction SilentlyContinue).Name
        $filterPath = "$($entry.PSPath)\Linkage"
        if ($name -and (Test-Path $filterPath)) {
            Write-Host "    NDIS 过滤器: $name" -ForegroundColor White
            $filterDrivers += $name
        }
    }
}

# 方法2: 通过 netsh
Write-Host "`n  [netsh 显示的活动过滤器]" -ForegroundColor Yellow
netsh wfp show filters 2>&1 | Select-Object -First 20 | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }

# ============================================================
# 3. 网络适配器详细信息 - RSS, Offload, 中断调解
# ============================================================

Write-Section "3. 网络适配器详细配置 (RSS/Offload/中断)"

$adapters = Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } | Sort-Object InterfaceIndex

foreach ($adapter in $adapters) {
    Write-Host "`n  --- $($adapter.Name) ($($adapter.InterfaceDescription)) ---" -ForegroundColor Green

    # 基础信息
    Write-Host "    驱动: $($adapter.DriverFileName) v$($adapter.DriverVersion) ($($adapter.DriverDate))" -ForegroundColor Gray
    Write-Host "    链接速度: $($adapter.LinkSpeed)" -ForegroundColor Gray
    Write-Host "    MAC: $($adapter.MacAddress)" -ForegroundColor DarkGray

    # RSS (Receive Side Scaling) - 关键！
    $rss = Get-NetAdapterRss -Name $adapter.Name -ErrorAction SilentlyContinue
    if ($rss) {
        $rssColor = if ($rss.Enabled -eq $true) { "Green" } else { "Red" }
        Write-Host "    RSS (接收方缩放): " -NoNewline
        Write-Host "$($rss.Enabled)" -ForegroundColor $rssColor
        if ($rss.Enabled) {
            Write-Host "      基础处理器: $($rss.BaseProcessorNumber)" -ForegroundColor Gray
            Write-Host "      最大处理器: $($rss.MaxProcessorNumber)" -ForegroundColor Gray
            Write-Host "      处理器数量: $($rss.NumberOfReceiveQueues)" -ForegroundColor Gray
            Write-Host "      Profile: $($rss.Profile)" -ForegroundColor Gray
        } else {
            Write-Host "      [!!] RSS 已关闭! 所有网络中断都在 CPU0，这会导致 DPC 集中!" -ForegroundColor Red
        }
    } else {
        Write-Host "    RSS: 不支持或未查询到" -ForegroundColor Yellow
    }

    # Checksum Offload
    $ipOffload = Get-NetIPConfiguration -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue

    # Interrupt Moderation
    $advancedProps = Get-NetAdapterAdvancedProperty -Name $adapter.Name -ErrorAction SilentlyContinue

    $keyProps = @(
        "Interrupt Moderation",
        "Interrupt Throttle Rate",
        "Receive Buffers",
        "Transmit Buffers",
        "RSS",
        "Receive Side Scaling",
        "TCP Checksum Offload",
        "UDP Checksum Offload",
        "Large Send Offload",
        "Gigabit Lite",
        "Energy Efficient Ethernet",
        "Power Management",
        "Wake on LAN",
        "Speed & Duplex",
        "Flow Control",
        "Jumbo Packet",
        "MTU"
    )

    foreach ($propName in $keyProps) {
        $prop = $advancedProps | Where-Object { $_.DisplayName -eq $propName -or $_.RegistryKeyword -eq $propName }
        if ($prop) {
            $displayVal = if ($prop.DisplayValue) { $prop.DisplayValue } else { $prop.RegistryValue }
            $valColor = if ($propName -match "Energy|Wake|Power" -and "$displayVal" -match "Enabled") { "Yellow" } else { "Gray" }
            Write-Host "    $($prop.DisplayName): $displayVal" -ForegroundColor $valColor
        }
    }

    # 电源管理
    $powerMgmt = Get-NetAdapterPowerManagement -Name $adapter.Name -ErrorAction SilentlyContinue
    if ($powerMgmt) {
        $pmProps = $powerMgmt | Get-Member -MemberType Property | Where-Object { $_.Name -notmatch "^PS" } | Select-Object -ExpandProperty Name
        foreach ($pm in $pmProps) {
            $val = $powerMgmt.$pm
            if ($val -is [bool] -and $val -eq $true) {
                Write-Host "    电源管理 - ${pm}: 启用 (可能增加延迟)" -ForegroundColor Yellow
            }
        }
    }
}

# ============================================================
# 4. TCP 全局参数
# ============================================================

Write-Section "4. TCP 全局参数"

Write-Host "`n  [TCP Global Settings]" -ForegroundColor Yellow
$tcpGlobal = netsh interface tcp show global 2>&1
$tcpGlobal | ForEach-Object {
    if ($_ -match "自动调谐" -or $_ -match "Auto-Tuning" -or $_ -match "接收窗口" -or $_ -match "Window") {
        $color = if ($_ -match "disabled|禁用|restricted|受限") { "Red" } elseif ($_ -match "normal|正常") { "Green" } else { "Yellow" }
        Write-Host "    $_" -ForegroundColor $color
    } else {
        Write-Host "    $_" -ForegroundColor Gray
    }
}

Write-Host "`n  [TCP Chimney Offload]" -ForegroundColor Yellow
netsh int tcp show chimney 2>&1 | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }

Write-Host "`n  [TCP Security]" -ForegroundColor Yellow
netsh int tcp show security 2>&1 | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }

Write-Host "`n  [TCP Statistics]" -ForegroundColor Yellow
netsh int ip show stats 2>&1 | ForEach-Object { Write-Host "    $_" -ForegroundColor Gray }

# ============================================================
# 5. 代理/VPN/过滤工具深度检测
# ============================================================

Write-Section "5. 代理/VPN/网络工具深度检测"

# 运行中的网络相关进程
Write-Host "`n  [网络相关进程]" -ForegroundColor Yellow
$netProcesses = Get-Process | Where-Object {
    $_.ProcessName -match "mihomo|clash|verge|warp|cloudflare|v2ray|xray|ssr|ss-local|trojan|sing-box|hysteria|naiveproxy|tun2socks|privoxy|tor|proxy|vpn|netch|leaf|brook|gost|dnscrypt|shadowsocks|WireGuard|openvpn|tinc|zerotier|tailscale|frp|ngrok|peanut|oray|hsk|awesun|todesk|rustdesk|sunlogin|AnyDesk"
} | Select-Object ProcessName, Id, CPU, WorkingSet64, Path

foreach ($proc in $netProcesses) {
    $mem = [math]::Round($proc.WorkingSet64 / 1MB, 1)
    Write-Host "    PID=$($proc.Id) $($proc.ProcessName) (${mem}MB) -> $($proc.Path)" -ForegroundColor Red
}

if (-not $netProcesses) {
    Write-Host "    未检测到代理/VPN进程" -ForegroundColor Green
}

# TUN 模式适配器
Write-Host "`n  [TUN 虚拟网卡检测]" -ForegroundColor Yellow
$tunAdapters = Get-NetAdapter | Where-Object {
    $_.InterfaceDescription -match "TUN|TAP|Wintun|Wintun|ClashTUN|Mihomo|tun2socks|WireGuard|ZeroTier|Tailscale|Oray|UnionFS|Meta|sing-tun"
}
foreach ($tun in $tunAdapters) {
    Write-Host "    [!!] TUN 适配器: $($tun.Name) ($($tun.InterfaceDescription)) - 状态: $($tun.Status)" -ForegroundColor Red
    Write-Host "         -> TUN 模式会劫持所有流量，是 DPC 高的主要原因之一" -ForegroundColor DarkRed
}

# 系统代理设置
Write-Host "`n  [系统代理设置]" -ForegroundColor Yellow
$proxyEnabled = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue).ProxyEnable
$proxyServer = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue).ProxyServer
$proxyOverride = (Get-ItemProperty "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue).ProxyOverride

Write-Host "    代理启用: $proxyEnabled" -ForegroundColor $(if ($proxyEnabled) { "Yellow" } else { "Gray" })
Write-Host "    代理地址: $proxyServer" -ForegroundColor $(if ($proxyServer) { "Yellow" } else { "Gray" })
Write-Host "    代理绕过: $proxyOverride" -ForegroundColor Gray

# Winsock 排序提供者 (LSP)
Write-Host "`n  [Winsock 提供者 (LSP 分层服务)]" -ForegroundColor Yellow
$winsockProviders = netsh winsock show catalog 2>&1
$winsockProviders | ForEach-Object {
    if ($_ -match "Provider|Entry|Path|Name") {
        Write-Host "    $_" -ForegroundColor Gray
    }
}

# ============================================================
# 6. 网络绑定 - 适配器上绑定了多少东西
# ============================================================

Write-Section "6. 网络适配器绑定 (越多越卡)"

foreach ($adapter in $adapters) {
    Write-Host "`n  [$($adapter.Name)]" -ForegroundColor Green
    $bindings = Get-NetAdapterBinding -Name $adapter.Name -ErrorAction SilentlyContinue |
        Where-Object { $_.Enabled -eq $true } |
        Select-Object DisplayName, ComponentID

    foreach ($b in $bindings) {
        $color = if ($b.ComponentID -match "ms_|tcpip|wanarp|ndiswan|tunnel|wfp|vvpn|oray|clash|mihomo|wintun|tap|tun2socks") {
            "Yellow"
        } else {
            "Gray"
        }
        Write-Host "    [绑定] $($b.DisplayName) ($($b.ComponentID))" -ForegroundColor $color
    }
}

# ============================================================
# 7. 当前网络活动快照
# ============================================================

Write-Section "7. 当前网络活动 (Top 10 连接数最多的进程)"

$netStats = Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue |
    Group-Object OwningProcess |
    Sort-Object Count -Descending |
    Select-Object -First 10

foreach ($stat in $netStats) {
    $proc = Get-Process -Id $stat.Name -ErrorAction SilentlyContinue
    $name = if ($proc) { $proc.ProcessName } else { "PID:$($stat.Name)" }
    Write-Host "    $name : $($stat.Count) 个活动连接" -ForegroundColor White
}

# ============================================================
# 8. DNS 配置
# ============================================================

Write-Section "8. DNS 配置"

foreach ($adapter in $adapters) {
    $dns = Get-DnsClientServerAddress -InterfaceIndex $adapter.InterfaceIndex -ErrorAction SilentlyContinue
    Write-Host "`n  [$($adapter.Name)]" -ForegroundColor Green
    foreach ($d in $dns) {
        Write-Host "    $($d.AddressFamily): $($d.ServerAddresses -join ', ')" -ForegroundColor Gray
    }
}

# ============================================================
# 9. 网络栈重置建议
# ============================================================

Write-Section "9. 诊断总结"

$issues = @()

# 检查 RSS
foreach ($adapter in $adapters) {
    $rss = Get-NetAdapterRss -Name $adapter.Name -ErrorAction SilentlyContinue
    if ($rss -and $rss.Enabled -eq $false) {
        $issues += "[严重] $($adapter.Name) 的 RSS 已关闭，所有网络 DPC 堆在 CPU0。修复: Enable-NetAdapterRss `"$($adapter.Name)`""
    }
}

# 检查 TUN
if ($tunAdapters) {
    $issues += "[注意] 检测到 TUN 虚拟网卡 ($($tunAdapters.Count) 个)，TUN 模式会显著增加 tcpip.sys DPC"
}

# 检查代理进程
if ($netProcesses) {
    $issues += "[注意] 检测到 $($netProcesses.Count) 个代理/VPN 进程在运行"
}

# 检查电源管理
foreach ($adapter in $adapters) {
    $powerMgmt = Get-NetAdapterPowerManagement -Name $adapter.Name -ErrorAction SilentlyContinue
    if ($powerMgmt -and $powerMgmt.SelectiveSuspend -eq $true) {
        $issues += "[建议] $($adapter.Name) 开启了选择性挂起，可能导致偶发延迟"
    }
}

# TCP autotuning
$tcpAuto = netsh interface tcp show global 2>&1 | Select-String -Pattern "自动调谐|Auto-Tuning"
if ($tcpAuto -match "disabled|禁用|restricted|受限") {
    $issues += "[建议] TCP 接收窗口自动调谐未设为 normal，修复: netsh int tcp set global autotuninglevel=normal"
}

if ($issues.Count -gt 0) {
    Write-Host "`n  发现以下问题:`n" -ForegroundColor Red
    $i = 1
    foreach ($issue in $issues) {
        Write-Host "  $i. $issue`n" -ForegroundColor Yellow
        $i++
    }
} else {
    Write-Host "`n  未发现明显配置问题" -ForegroundColor Green
}

Write-Host "`n$('='*60)" -ForegroundColor Cyan
Write-Host "  诊断完成" -ForegroundColor Green
Write-Host "  日志: $logFile" -ForegroundColor Gray
Write-Host "  请将日志内容发给 Claude 分析" -ForegroundColor Gray
Write-Host "$('='*60)`n" -ForegroundColor Cyan

Stop-Transcript | Out-Null
