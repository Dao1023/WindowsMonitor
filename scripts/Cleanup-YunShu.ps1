#Requires -Version 5.1
<#
 凌界 / YunShu（杭州亿格云「云舒」）卸载后残留清理
 用法：以【管理员】身份运行
   - 管理员 PowerShell 中： powershell -ExecutionPolicy Bypass -File .\scripts\Cleanup-YunShu.ps1
   - 或右键此脚本 -> 用 PowerShell 运行（需先同意 UAC 提权）

 仅清理卸载后留下的死文件/空目录。监控功能在卸载时已停用，
 此脚本只是把"尸体"收干净，防止重装时复活。
#>

$ErrorActionPreference = 'SilentlyContinue'

# ---- 管理员检查 ----
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host ''
    Write-Host '[!] Administrator required.' -ForegroundColor Red
    Write-Host '    Right-click -> Run with PowerShell as Administrator,'
    Write-Host '    or run in an elevated PowerShell window.'
    Write-Host ''
    Read-Host 'Press Enter to exit'
    exit 1
}

# ---- 残留目标（驱动文件 + 安装/数据目录）----
$targets = @(
    'C:\Windows\System32\drivers\pigeon.sys',
    'C:\Windows\System32\drivers\BzProtect.sys',
    'C:\Program Files\YunShu',
    'C:\ProgramData\YunShu',
    'C:\Users\Dao\AppData\Roaming\YunShu',
    'C:\Users\Dao\AppData\Local\Temp\YunShu'
)

Write-Host ''
Write-Host '=== YunShu (LingJie) leftover cleanup ===' -ForegroundColor Cyan
Write-Host ''

$failCount = 0
foreach ($t in $targets) {
    if (-not (Test-Path -LiteralPath $t)) {
        Write-Host "[skip] not present : $t" -ForegroundColor DarkGray
        continue
    }
    try {
        Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction Stop
        Write-Host "[OK]   deleted     : $t" -ForegroundColor Green
    } catch {
        Write-Host "[FAIL]             : $t" -ForegroundColor Yellow
        Write-Host "       -> $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host '       (may need a reboot, then re-run this script)' -ForegroundColor DarkGray
        $failCount++
    }
}

Write-Host ''
if ($failCount -eq 0) {
    Write-Host 'All leftovers removed.' -ForegroundColor Green
} else {
    Write-Host "$failCount item(s) could not be removed. Reboot and re-run." -ForegroundColor Yellow
}
Write-Host ''
Read-Host 'Press Enter to exit'
