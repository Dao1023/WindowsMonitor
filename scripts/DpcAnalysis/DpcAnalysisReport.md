# Windows 网络栈 DPC 瓶颈分析报告

> ⚠️ **【2026-06-26 更正】本报告的结论已被推翻。**
>
> 报告认定卡顿根因是「AX201 无 RSS / 工业协议绑定 / Clash」，但后续验证发现这些**都不是主因**——网络 ISR 总占比仅 0.009%，优化后卡顿依旧。真正的元凶是**亿格云「凌界 / 云舒」企业监控客户端**的内核过滤驱动 `pigeon.sys` + `BzProtect.sys`。卸载凌界后，最高中断延迟从 **253 ms 暴降到 2.7 ms**，卡顿与爆音消失。
>
> 本报告保留作历史记录（它代表了"按总量分析"的错误方向）。真相见：
> - [凌界云舒监控软件取证报告](../../docs/凌界云舒_监控软件取证报告.md)
> - [卡顿根因分析报告](../../docs/卡顿根因分析报告.md)
> - 项目总览与完整历程：[根 README](../../README.md)

> 分析日期：2026-04-13
> 分析工具：xperf (Windows Performance Toolkit)
> 目标：定位偶发性系统卡顿的内核层根因

## 1. 问题现象

Windows 11 笔记本偶发性严重卡顿，表现为：
- 鼠标/键盘响应延迟
- 音频爆音/断续
- 窗口切换卡顿
- 在使用浏览器、聊天软件时更容易触发

## 2. 分析方法

使用 xperf 进行内核级 DPC/ISR 追踪，配合 CPU 采样分析：

| 脚本 | 用途 |
|------|------|
| `DpcXperfCapture.ps1` | 基础 DPC/ISR 采集与分析 |
| `DpcDeepTrace.ps1` | 深度多维度分析（DPC 直方图 + CPU 热点函数 + 进程分析） |
| `NetworkStackDiag.ps1` | 网络栈配置诊断（WFP/NDIS/RSS/TCP/代理/绑定） |

## 3. 核心发现

### 3.1 tcpip.sys DPC 集中在 CPU0

```
tcpip.sys DPC 时间分布 (15s 采集):
  CPU0:  187,028 usec (1.09%)  ← 几乎全部
  CPU1-13: 各 0~142 usec (≈0%)
```

**原因：Intel AX201 Wi-Fi 不支持 RSS (Receive Side Scaling)**

所有网络中断和 DPC 被强制在 CPU0 上串行处理，无法分散到多核。

### 3.2 网络栈处理链路

```
WiFi 硬件中断 (ISR)
  → DPC 排队 → 全部在 CPU0
    → ndis.sys (NDIS 层)
      → NETIO.SYS (网络 I/O 调度)
        → wfplwfs.sys (WFP 过滤，每个包)
          → tcpip.sys (TCP/IP 协议)  ← 瓶颈点
            → afd.sys (Winsock)
              → 用户进程
```

### 3.3 网络流量 Top 消费者

| 排名 | 进程 | CPU 时间 | 说明 |
|-----|------|---------|------|
| 1 | msedge.exe (多进程) | ~60s | 浏览器，最大流量源 |
| 2 | YunShu.exe + Plugin | ~6.5s | 云舒同步，持续传输 |
| 3 | WXWorkWeb.exe | ~2.3s | 企业微信 |
| 4 | QQ.exe | ~1.3s | QQ 聊天 |
| 5 | cloudmusic.exe | ~1.3s | 网易云音乐 |

当多个应用同时产生大量网络 I/O，全部在 CPU0 的 tcpip.sys 中串行处理，导致 CPU0 过载。

### 3.4 Clash Verge 的影响

对比测试表明 Clash Verge 系统代理模式显著加剧问题：

| 状态 | tcpip.sys CPU0 DPC | DPC 总数 |
|------|-------------------|---------|
| Clash 开启 | 470,548 usec (2.55%) | 45,906 |
| Clash 关闭 | 288,336 usec (1.70%) | 59,268 |
| 无 Clash | 187,028 usec (1.09%) | 54,887 |

Clash 作为系统代理，每个网络请求都经过其用户态转发 (127.0.0.1:7897)，增加了内核态-用户态切换开销。

### 3.5 不必要的网络协议绑定

WLAN 适配器上绑定了 15 个协议，其中多个工业协议完全不必要：

| 协议 | 影响 | 建议 |
|------|------|------|
| SIMATIC Industrial Ethernet (ISO) | 每包过滤 | 禁用 |
| PROFINET IO DCP/LLDP | 每包过滤 | 禁用 |
| PROFINET IO RT-Protocol | 每包过滤 | 禁用 |
| Neu GigEVision Image Filter | 每包过滤 | 禁用 |
| Npcap Packet Driver | 抓包驱动 | 禁用 |
| Microsoft LLDP | 链路层发现 | 可禁用 |

### 3.6 其他内核热点

| 模块 | CPU 时间 | 说明 |
|------|---------|------|
| ntoskrnl.exe | 6,463,908 usec (2.69%) | 内核主模块，正常 |
| igdkmdn64.sys | 353,528 usec (0.15%) | Intel GPU 驱动 |
| Netwtw16.sys | 123,568 usec (0.05%) | Intel Wi-Fi 驱动 |
| dxgmms2.sys | 136,795 usec (0.06%) | DirectX 内存管理 |
| tcpip.sys | 73,138 usec (0.03%) | TCP/IP 协议栈 |

## 4. 解决方案

### 方案 A：减少 CPU0 竞争（立即有效，无需硬件）

1. **减少并发网络应用**
   - 不听歌时关闭 cloudmusic.exe
   - 工作时段暂停 YunShu 同步
   - 减少 Edge 标签页数量
   - 开启 Edge 效率模式（设置 → 系统 → 效率模式）

2. **清理不必要的网络绑定**
   ```powershell
   Disable-NetAdapterBinding -Name "WLAN" -ComponentID "Siem_ISOTrans"
   Disable-NetAdapterBinding -Name "WLAN" -ComponentID "s7PnDiscoveryDriver"
   Disable-NetAdapterBinding -Name "WLAN" -ComponentID "SI_SNPNIO"
   Disable-NetAdapterBinding -Name "WLAN" -ComponentID "HKR_neuGEVFilter"
   Disable-NetAdapterBinding -Name "WLAN" -ComponentID "INSECURE_NPCAP"
   ```

3. **Clash 优化**
   - 日常使用关闭 Clash，仅在需要代理时开启
   - 使用规则模式代替全局模式，减少不必要的流量转发

### 方案 B：注册表调优

```powershell
# 提高系统网络响应性
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" `
    -Name "NetworkThrottlingIndex" -Value 0xFFFFFFFF -Type DWord
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" `
    -Name "SystemResponsiveness" -Value 10 -Type DWord

# 禁用 Nagle 算法（减少小包延迟）
$adapter = Get-NetAdapter | Where-Object { $_.Name -eq "WLAN" }
New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($adapter.InterfaceGuid)" `
    -Name "TcpAckFrequency" -Value 1 -Type DWord -Force
New-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($adapter.InterfaceGuid)" `
    -Name "TCPNoDelay" -Value 1 -Type DWord -Force
```

### 方案 C：有线网络（根治）

使用 USB 千兆网卡 + 网线。有线网卡支持 RSS，网络 DPC 会自动分散到多核，彻底解决 CPU0 瓶颈。

### 方案 D：Windows Defender 优化

```powershell
# 排除高流量路径
Add-MpPreference -ExclusionPath "C:\Users\Dao\AppData\Local\Microsoft\Edge"
Add-MpPreference -ExclusionPath "C:\Users\Dao\AppData\Local\Doubao"
```

## 5. 根因总结

```
卡顿根因 = Intel AX201 无 RSS (硬件限制)
         + 多个网络密集型应用并发 (Edge/YunShu/QQ/云音乐)
         + 工业协议绑定增加额外过滤开销
         + Clash 系统代理增加内核-用户态切换
         + 所有网络处理串行堆积在 CPU0

当 CPU0 被 DPC 占满 → 用户输入/音频/渲染排队等待 → 感知为卡顿
```

## 6. 采集数据清单

| 文件 | 内容 |
|------|------|
| `logs/xperf/dpc_20260413_133016.txt` | 首次 DPC 采集（Clash 运行中） |
| `logs/xperf/dpc_20260413_134154_after_fix.txt` | 禁用工业绑定后 |
| `logs/xperf/dpc_20260413_134517_after_fix.txt` | 关闭 Clash 后 |
| `logs/xperf/deep_20260413_141212_dpcisr.txt` | 深度 DPC 分析 |
| `logs/xperf/deep_20260413_141212_profile_detail.txt` | CPU 热点函数（按进程+模块） |
| `logs/xperf/deep_20260413_141212_cswitch_process.txt` | CPU 按进程分布 |
| `logs/xperf/deep_20260413_141212_summary.txt` | 综合摘要 |
| `logs/network_diag/netdiag_20260413_133719.txt` | 网络栈诊断 |
