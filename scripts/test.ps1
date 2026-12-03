<#
test.ps1 - 一键测试猫抓调用逍遥一仙是否生效
检查: 1)catdl协议注册 2)依赖文件 3)模拟一次猫抓调用(仅DryRun不真下载)
运行: powershell -ExecutionPolicy Bypass -File .\test.ps1 [-PanelMode]
  -PanelMode: 面板调用时使用，直接跑桥接脚本(同进程，不弹窗)，不经过 URLProtocol。
#>
param([switch] $PanelMode)

$ErrorActionPreference = 'Continue'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$exeDir    = Split-Path -Parent $scriptDir
$logFile   = Join-Path $env:TEMP 'catcatch_xyyx.log'
$pass = 0; $fail = 0
$opName = '测试'
$reasons = New-Object 'System.Collections.Generic.List[string]'

# 定位部署目录：从源包目录双击时，自动改用注册表指向的已部署副本做检查
function Resolve-DeployDir {
    $regCmd = 'HKCU:\Software\Classes\catdl\shell\open\command'
    $reg = Get-ItemProperty -LiteralPath $regCmd -ErrorAction SilentlyContinue
    if ($reg) {
        $t = [string]$reg.Target
        # 兼容两种 Target 格式：
        #   旧 = powershell ... -File "部署目录\catcatch_xyyx.ps1"
        #   新 = "部署目录\catcatch_launcher.exe" "部署目录\catcatch_xyyx.ps1"
        $cands = @()
        if ($t -match '(?i)-File\s+"([^"]+)"') { $cands += $Matches[1] }
        foreach ($m in [regex]::Matches($t, '"([^"]*catcatch_xyyx\.ps1)"')) { $cands += $m.Groups[1].Value }
        foreach ($cand in $cands) {
            $d = Split-Path -Parent $cand
            if ($d -and (Test-Path -LiteralPath (Join-Path $d 'downloader.path'))) { return $d }
        }
    }
    return $null
}
$checkDir = Resolve-DeployDir
if ($checkDir -and ($checkDir -ine $scriptDir)) {
    Write-Host ("[i] 当前为源包目录，自动定位到已部署副本: " + $checkDir) -ForegroundColor Yellow
} else {
    $checkDir = $scriptDir
}

function Write-FailLog {
    $desktop = $env:CATCATCH_DESKTOP
    if (-not $desktop) { $desktop = [Environment]::GetFolderPath('Desktop') }
    if (-not $desktop) { $desktop = Join-Path $env:USERPROFILE 'Desktop' }
    $ts = Get-Date -Format 'yyyyMMdd_HHmmss'
    $path = Join-Path $desktop ("catcatch_{0}失败_{1}.txt" -f $opName, $ts)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("猫抓调用逍遥一仙 - 失败日志")
    [void]$sb.AppendLine("操作   : " + $opName)
    [void]$sb.AppendLine("时间   : " + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$sb.AppendLine("机器   : " + $env:COMPUTERNAME)
    [void]$sb.AppendLine("脚本目录: " + $scriptDir)
    [void]$sb.AppendLine("检查目录: " + $script:checkDir)
    [void]$sb.AppendLine("------------------------------------")
    [void]$sb.AppendLine("失败原因:")
    foreach ($r in $reasons) { [void]$sb.AppendLine("  - " + $r) }
    try {
        [System.IO.File]::WriteAllText($path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
        Write-Host ("  失败日志: " + $path) -ForegroundColor Yellow
    } catch {
        Write-Host ("  [警告] 无法写入失败日志: " + $_.Exception.Message) -ForegroundColor Yellow
    }
}

function OK([string]$m)   { $script:pass++; Write-Host ("  [OK]   " + $m) -ForegroundColor Green }
function BAD([string]$m)  { $script:fail++; [void]$reasons.Add($m); Write-Host ("  [FAIL] " + $m) -ForegroundColor Red }

Write-Host "===== 猫抓调用逍遥一仙 - 生效测试 =====" -ForegroundColor Cyan

# --- 1. 协议注册 ---
Write-Host "`n[1/3] 检查 catdl 协议注册:"
$cmdKey = 'Registry::HKEY_CLASSES_ROOT\catdl\shell\open\command'
$reg = Get-ItemProperty -Path $cmdKey -ErrorAction SilentlyContinue
if (-not $reg) {
    BAD "catdl 协议未注册 -> 请先运行 一键部署.bat"
} else {
    OK "catdl 协议已注册"
    Write-Host ("         处理器: " + $reg.'(default)') -ForegroundColor DarkGray
    Write-Host ("         Target : " + $reg.Target) -ForegroundColor DarkGray
    $t = [string]$reg.Target
    $protoRoot = Get-Item -Path 'Registry::HKEY_CLASSES_ROOT\catdl' -ErrorAction SilentlyContinue
    if ($protoRoot -and ($null -ne $protoRoot.GetValue('URL Protocol'))) { OK "URL Protocol 标记存在" } else { BAD "缺少 URL Protocol 空值标记" }
    if ($t -match '(?i)catcatch_xyyx\.ps1') { OK "Target 指向桥接脚本" } else { BAD "Target 未指向桥接脚本" }
    # 兼容两种 Target 格式：旧=powershell -File "脚本"；新="启动器.exe" "脚本"
    $scriptPathOk = $false
    foreach ($m in [regex]::Matches($t, '"([^"]*catcatch_xyyx\.ps1)"')) {
        if (Test-Path -LiteralPath $m.Groups[1].Value) { $scriptPathOk = $true; break }
    }
    if ($scriptPathOk) { OK "Target 指向的脚本文件存在" } else { BAD "Target 未指向有效脚本" }
    if ($t -match '(?i)powershell|catcatch_launcher\.exe') { OK "Target 使用有效启动程序(PowerShell/启动器)" } else { BAD "Target 启动程序异常" }
}

# --- 2. 依赖文件（基于 checkDir：可能是源包目录或注册表指向的部署目录）---
Write-Host "`n[2/3] 检查依赖文件 (目录: $checkDir):"
$urlProto = Join-Path $checkDir 'URLProtocol.exe'
$wrapper  = Join-Path $checkDir 'catcatch_xyyx.ps1'
$exe      = $null
$exeCfg   = Join-Path $checkDir 'downloader.path'
if (Test-Path -LiteralPath $exeCfg) {
    $saved = [System.IO.File]::ReadAllText($exeCfg, [System.Text.Encoding]::UTF8).Trim()
    if ($saved -and (Test-Path -LiteralPath $saved)) { $exe = Get-Item -LiteralPath $saved }
}
if (-not $exe) {
    $probe = $checkDir
    for ($i = 0; $i -lt 3; $i++) {
        $exe = Get-ChildItem -LiteralPath $probe -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
               Sort-Object Name | Select-Object -First 1
        if ($exe) { break }
        $probe = Split-Path -Parent $probe
    }
}
if (Test-Path -LiteralPath $urlProto) { OK "URLProtocol.exe 存在" } else { BAD "缺少 URLProtocol.exe" }
if (Test-Path -LiteralPath $wrapper)  { OK "catcatch_xyyx.ps1 存在" } else { BAD "缺少桥接脚本" }
if (Test-Path -LiteralPath $exeCfg)   { OK "downloader.path 存在" } else { BAD "缺少 downloader.path，请先运行一键部署" }
if ($exe) { OK ("找到下载器: " + $exe.Name) } else { BAD "未找到 M3U8*.exe" }

# --- 3. 模拟猫抓调用 ---
Write-Host "`n[3/3] 模拟猫抓调用 (DryRun，不会真正下载):"
if ($reg -and (Test-Path -LiteralPath $urlProto)) {
    $before = 0
    if (Test-Path $logFile) { $before = (Get-Content $logFile -ErrorAction SilentlyContinue).Count }
    $testUrl = 'catdl:"https://example.com/test.m3u8" "https://example.com/" "__catcatch_test__" -DryRun'
    try {
        if ($PanelMode) {
            # 面板模式：用 .NET Process 后台跑桥接脚本，CreateNoWindow 确保不弹窗，
            # 且不经 URLProtocol 提权。等它写完日志再继续。
            $panelPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            if (-not (Test-Path -LiteralPath $panelPs)) { $panelPs = 'powershell.exe' }
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $panelPs
            $psi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $wrapper + '" "https://example.com/test.m3u8" "https://example.com/" "__catcatch_test__" -DryRun'
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            $proc = New-Object System.Diagnostics.Process
            $proc.StartInfo = $psi
            [void]$proc.Start()
            [void]$proc.WaitForExit(8000)
            $proc.Dispose()
        } else {
            & $urlProto $testUrl
        }
        # 5.1 冷启动较慢，轮询最多 10 秒直到日志出现本次标记
        $seen = $false
        for ($w = 0; $w -lt 20; $w++) {
            Start-Sleep -Milliseconds 500
            if (Test-Path $logFile) {
                $tail = @(Get-Content $logFile -Tail 40 -ErrorAction SilentlyContinue)
                if ($tail -match '__catcatch_test__') { $seen = $true; break }
            }
        }
        $lines = @()
        if (Test-Path $logFile) { $lines = @(Get-Content $logFile -ErrorAction SilentlyContinue) }
        $recent = @()
        if ($lines.Count -gt $before) { $recent = $lines[$before..($lines.Count - 1)] }
        if ($seen -or ($recent -match '__catcatch_test__')) { OK "调用链生效: URLProtocol -> PowerShell -> 桥接脚本" }
        else { BAD "未在日志看到本次调用，链路可能中断" }
        if ($recent -match 'DryRun skip launch') { OK "桥接脚本执行到启动前(已正确拦截真下载)" }
        if ($recent) {
            Write-Host "         ---- 本次日志 ----" -ForegroundColor DarkGray
            $recent | ForEach-Object { Write-Host ("         " + $_) -ForegroundColor DarkGray }
        }
    } catch {
        BAD ("模拟调用异常: " + $_.Exception.Message)
    }
} else {
    BAD "前置条件不满足，跳过调用测试"
}

# --- 汇总 ---
Write-Host ("`n===== 结果: {0} 通过 / {1} 失败 =====" -f $pass, $fail) -ForegroundColor Cyan
if ($fail -eq 0) {
    $tpl = 'catdl:"${url}" "${referer}" "${clipboard|exists:''*'',''${title}''|replaceAll:''\\'',''_''|replaceAll:''/'',''_''|filter:''_''}"'
    Write-Host ("全部通过。猫抓参数应填: " + $tpl) -ForegroundColor Green
    Write-Host ""
    Write-Host "========== 测试成功 ==========" -ForegroundColor Green
    exit 0
} else {
    Write-Host "存在失败项，请按上方提示处理。" -ForegroundColor Yellow
    Write-Host ""
    Write-Host "========== 测试失败 ==========" -ForegroundColor Red
    foreach ($r in $reasons) { Write-Host ("  原因: " + $r) -ForegroundColor Red }
    Write-FailLog
    exit 1
}
