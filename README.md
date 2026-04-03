# Windows 系统诊断脚本集合

针对「一上网就卡死」和「CPU 待机占用高」问题的诊断工具集。

## 脚本说明

### RealtimeMonitor.ps1

实时系统性能监控面板，控制台显示 CPU、内存、磁盘、网络状态，按 Ctrl+C 退出。

```powershell
.\RealtimeMonitor.ps1                      # 默认 1 秒刷新，显示前 5 进程
.\RealtimeMonitor.ps1 -Interval 2 -TopN 8  # 2 秒刷新，显示前 8 进程
```

不需要管理员权限。

### SystemDiagnostic.ps1

系统卡顿全面诊断，分析 DPC/ISR 延迟、系统资源、驱动问题、磁盘性能，生成综合诊断报告。

```powershell
.\SystemDiagnostic.ps1                           # 默认监控 10 秒
.\SystemDiagnostic.ps1 -Duration 15 -OutputPath ".\report.html"
.\SystemDiagnostic.ps1 -NoMonitor                # 跳过实时监控，只做静态诊断
```

需要管理员权限。

### DpcLatencyMonitor.ps1

DPC / 网络延迟实时监控，诊断上网卡死问题。监控 DPC 延迟、中断时间、网络栈驱动活动，检测 VPN/代理/远程工具冲突。

```powershell
.\DpcLatencyMonitor.ps1              # 默认监控 20 秒
.\DpcLatencyMonitor.ps1 -Duration 30
```

需要管理员权限。日志保存到 `logs/dpc/`。

### CpuIdleAnalyzer.ps1

CPU 空闲分析工具，诊断 CPU 待机占用偏高问题。包含 5 个模块：

1. **逐秒采样** — 每秒 CPU + 各核心占用率 + 核心分布柱状图 + 当前最高占用进程
2. **统计汇总** — 平均/最高/最低值、各核心占用分析、进程 CPU 排行榜
3. **常见元凶排查** — SysMain、搜索索引、遥测、Defender、后台应用、计划任务、电源方案
4. **时钟分辨率检测** — 检测定时器分辨率是否被软件降低（阻止 CPU 进入 C-State）
5. **诊断结论** — 汇总问题清单 + 可直接复制执行的修复命令

```powershell
.\CpuIdleAnalyzer.ps1                     # 默认采样 30 秒，阈值 5%
.\CpuIdleAnalyzer.ps1 -Duration 60 -Threshold 8
```

需要管理员权限。日志保存到 `logs/cpu_idle/`。

### DefenderExclusions.ps1

Windows Defender 排除项一键配置，给常用软件添加进程和路径排除，减少实时扫描对 CPU 的占用。

```powershell
.\DefenderExclusions.ps1
```

需要管理员权限。

## 使用方式

以管理员身份打开 PowerShell，执行对应脚本：

```powershell
# 允许运行脚本（只需执行一次）
Set-ExecutionPolicy RemoteSigned -Scope CurrentUser

# 运行诊断
.\scripts\CpuIdleAnalyzer.ps1
```

所有诊断日志自动保存到 `logs/` 目录。

## 实际诊断案例

本项目诞生于一次真实的 CPU 待机占用偏高诊断（14.5% → 9%，降 38%），历经以下优化步骤：

| 步骤 | 操作 | 效果 |
|------|------|------|
| 1 | 禁用 3 个虚拟显示设备 | dwm 不再霸榜，最大改善 |
| 2 | 禁用 SysMain / 遥测 / 搜索索引 | 服务层面清理 |
| 3 | 关闭 Intel Graphics Software | 省掉 PresentMonService |
| 4 | 关闭 ToDesk 后台服务 | 改为按需启动 |
| 5 | Defender 添加排除项 | MsMpEng 从 #1 降至 #9 |
| 6 | 关闭云舒 VPN 后台 | 改为按需启动 |
| 7 | 清理残留进程 | 进一步降低 |

核心发现：**虚拟显示设备**（向日葵、ToDesk、荣耀）导致 dwm 疯狂合成桌面，是 CPU 偏高的主因。
