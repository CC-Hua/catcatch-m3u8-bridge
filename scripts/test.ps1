<#
test.ps1 - 一键测试猫抓调用逍遥一仙是否生效
检查: 1)catdl协议注册 2)依赖文件 3)模拟一次猫抓调用(仅DryRun不真下载)
运行: powershell -ExecutionPolicy Bypass -File .\test.ps1 [-PanelMode]
  -PanelMode: 面板调用时附带，行为已与命令行一致（保留为兼容参数）。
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
        # 部署目录 = 默认处理器(启动器)所在目录，用它下面的 downloader.path 做二次确认
        $d0 = [string]$reg.'(default)'
        if ($d0 -match '^\s*"([^"]+)"') {
            $d = Split-Path -Parent $Matches[1]
            if ($d -and (Test-Path -LiteralPath (Join-Path $d 'downloader.path'))) { return $d }
            if ($d -and (Test-Path -LiteralPath (Join-Path $d 'catcatch_launcher.exe'))) { return $d }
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
    BAD "catdl 协议未注册 -> 请先运行一键部署"
} else {
    OK "catdl 协议已注册"
    $def = [string]$reg.'(default)'
    Write-Host ("         处理器: " + $def) -ForegroundColor DarkGray
    $protoRoot = Get-Item -Path 'Registry::HKEY_CLASSES_ROOT\catdl' -ErrorAction SilentlyContinue
    if ($protoRoot -and ($null -ne $protoRoot.GetValue('URL Protocol'))) { OK "URL Protocol 标记存在" } else { BAD "缺少 URL Protocol 空值标记" }
    # 默认值就是系统调用的处理器：必须直接指向启动器(无中转)
    $procPath = $null
    if ($def -match '^\s*"([^"]+)"') { $procPath = $Matches[1] }
    if ($procPath -and ((Split-Path -Leaf $procPath) -ieq 'catcatch_launcher.exe')) { OK "默认处理器为原生启动器(直连模式)" }
    else { BAD ("默认处理器不是 catcatch_launcher.exe: " + $def) }
    if ($procPath -and (Test-Path -LiteralPath $procPath)) { OK "处理器文件存在" } else { BAD ("处理器文件不存在: " + $procPath) }
    # 旧链注册表项应当已被清理
    if (-not $protoRoot -or ($null -eq $protoRoot.GetValue('shell\open\command\Target'))) { OK "无旧链注册表项(Target)" }
    else { BAD "仍有旧链注册表项 Target，请重新部署" }
}

# --- 2. 依赖文件（基于 checkDir：可能是源包目录或注册表指向的部署目录）---
Write-Host "`n[2/3] 检查依赖文件 (目录: $checkDir):"
$launcherExe = Join-Path $checkDir 'catcatch_launcher.exe'
$exe      = $null
$exeCfg   = Join-Path $checkDir 'downloader.path'
if (Test-Path -LiteralPath $exeCfg) {
    $saved = [System.IO.File]::ReadAllText($exeCfg, [System.Text.Encoding]::UTF8).Trim()
    # 与启动器一致：downloader.path 只给目录线索，实际用 M3U8.exe 或该目录最新的 M3U8*.exe
    $dir = if ($saved) { Split-Path -Parent $saved } else { '' }
    if ($dir -and (Test-Path -LiteralPath (Join-Path $dir 'M3U8.exe'))) {
        $exe = Get-Item -LiteralPath (Join-Path $dir 'M3U8.exe')
    } elseif ($dir -and (Test-Path -LiteralPath $dir)) {
        $exe = Get-ChildItem -LiteralPath $dir -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
               Sort-Object LastWriteTime -Descending | Select-Object -First 1
    }
    if (-not $exe -and $saved -and (Test-Path -LiteralPath $saved)) { $exe = Get-Item -LiteralPath $saved }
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
if (Test-Path -LiteralPath $launcherExe) { OK "catcatch_launcher.exe 存在" } else { BAD "缺少 catcatch_launcher.exe" }
# 旧链文件不应再存在（部署时会自动清理）
if (Test-Path -LiteralPath (Join-Path $checkDir 'URLProtocol.exe')) { BAD "仍有旧链文件 URLProtocol.exe，请重新部署" } else { OK "无旧链文件(URLProtocol.exe)" }
if (Test-Path -LiteralPath (Join-Path $checkDir 'catcatch_xyyx.ps1')) { BAD "仍有旧链文件 catcatch_xyyx.ps1，请重新部署" } else { OK "无旧链文件(桥接脚本)" }
# 部署目录应保持最小：只留启动器 + 图标 + downloader.path，不该有脚本副本
if ($checkDir -ine $scriptDir) {
    $leftovers = @(Get-ChildItem -LiteralPath $checkDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in @('.ps1', '.bat', '.cmd') })
    if ($leftovers.Count -eq 0) { OK "部署目录已最小化(无脚本副本)" }
    else { BAD ("部署目录仍有多余脚本: " + (($leftovers | ForEach-Object { $_.Name }) -join ', ')) }
} else { OK "源包目录，跳过最小化检查" }
if (Test-Path -LiteralPath $exeCfg)   { OK "downloader.path 存在" } else { BAD "缺少 downloader.path，请先运行一键部署" }
if ($exe) { OK ("找到下载器: " + $exe.Name) } else { BAD "未找到 M3U8*.exe" }

# --- 3. 模拟猫抓调用 ---
Write-Host "`n[3/3] 模拟猫抓调用 (DryRun，不会真正下载):"
if ($reg -and $procPath -and (Test-Path -LiteralPath $procPath)) {
    $before = 0
    if (Test-Path $logFile) { $before = @(Get-Content $logFile -Encoding UTF8 -ErrorAction SilentlyContinue).Count }
    $testUrl = 'catdl:"https://example.com/test.m3u8" "https://example.com/" "__catcatch_test__" -DryRun'
    try {
        # 走 ShellExecute 触发协议：系统按注册表的 "%1" 做字面替换，与浏览器点击同形态。
        # 再补一次命令行拆分形态与猫抓真实编码形态，三种都验。
        $defVal = [string]$reg.'(default)'
        Write-Host ("         处理器: " + $defVal) -ForegroundColor DarkGray
        # ① 经 shell 触发（与浏览器/猫抓点击同一路径）
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $testUrl
        $psi.UseShellExecute = $true
        $psi.CreateNoWindow = $true
        try { [void][System.Diagnostics.Process]::Start($psi) }
        catch { BAD ("ShellExecute 触发失败: " + $_.Exception.Message) }
        Start-Sleep -Milliseconds 800
        # ② 再按注册表 "%1" 的字面替换拼一次命令行：这是 argv 会被拆碎的形态，
        #    必须靠启动器自己还原原始命令行（单参数直调掩盖不了这个问题）
        $defProc = $null
        if ($defVal -match '^\s*"([^"]+)"') { $defProc = $Matches[1] }
        if ($defProc -and (Test-Path -LiteralPath $defProc)) {
            $psi2 = New-Object System.Diagnostics.ProcessStartInfo
            $psi2.FileName = $defProc
            $psi2.Arguments = ' "' + $testUrl + '"'
            $psi2.UseShellExecute = $false
            $psi2.CreateNoWindow = $true
            try { $p2 = [System.Diagnostics.Process]::Start($psi2); [void]$p2.WaitForExit(8000) }
            catch { BAD ("字面替换形态触发失败: " + $_.Exception.Message) }
        }
        Start-Sleep -Milliseconds 600
        # ③ 再按猫抓真实传参形态打一次：整条模板被 URL 编码(引号=%22、空格=%20)、单参数
        $encUrl = 'catdl:%22https://example.com/test.m3u8?a=1&b=2%22%20%22https://example.com/%22%20%22__catcatch_enc__%22%20-DryRun'
        if ($defProc -and (Test-Path -LiteralPath $defProc)) {
            $psi3 = New-Object System.Diagnostics.ProcessStartInfo
            $psi3.FileName = $defProc
            $psi3.Arguments = ' "' + $encUrl + '"'
            $psi3.UseShellExecute = $false
            $psi3.CreateNoWindow = $true
            try { $p3 = [System.Diagnostics.Process]::Start($psi3); [void]$p3.WaitForExit(8000) }
            catch { BAD ("编码形态触发失败: " + $_.Exception.Message) }
        }
        # 5.1 冷启动较慢，轮询最多 10 秒直到日志出现本次标记
        $seen = $false
        for ($w = 0; $w -lt 20; $w++) {
            Start-Sleep -Milliseconds 500
            if (Test-Path $logFile) {
                # 只看本次新增行，避免匹配到历史调用残留的标记而提前判定
                $all = @(Get-Content $logFile -Encoding UTF8 -ErrorAction SilentlyContinue)
                if ($all.Count -gt $before) {
                    $fresh = @($all[$before..($all.Count - 1)])
                    if ($fresh -match '__catcatch_test__') { $seen = $true; break }
                }
            }
        }
        $lines = @()
        if (Test-Path $logFile) { $lines = @(Get-Content $logFile -Encoding UTF8 -ErrorAction SilentlyContinue) }
        $recent = @()
        if ($lines.Count -gt $before) { $recent = $lines[$before..($lines.Count - 1)] }
        if ($seen -or ($recent -match '__catcatch_test__')) { OK "调用链生效: 默认处理器 -> 原生启动器 -> 下载器" }
        else { BAD "未在日志看到本次调用，链路可能中断" }
        # 入参形态断言：真实点击必须是 cmdline 还原，而不是被拆碎后的 argv
        if ($recent -match 'entry=raw-protocol\(cmdline\)') { OK "入参按原始命令行还原(拆碎形态可纠正)" }
        elseif ($recent -match 'entry=raw-protocol\(single\)') { OK "入参为整串单参数形态" }
        elseif ($recent -match 'entry=argv') { OK "入参为 argv 形态(命令行已切分)" }
        elseif ($recent) { BAD "入参形态异常: 未识别协议串入口" }
        # 关键正确性：url 与 title 必须原样还原，带空格/中文不能丢
        if (($recent -match 'Url=https://example\.com/test\.m3u8\b') -and ($recent -match 'Title=__catcatch_test__')) { OK "url/title 原样还原" }
        else { BAD "url/title 还原异常(被拆碎或丢字符)" }
        # 真实点击形态：整条被 URL 编码(引号=%22、空格=%20)，必须能还原
        if (($recent -match 'decoded=percent') -and ($recent -match 'Title=__catcatch_enc__')) { OK "URL 编码形态已还原(%22/%20)" }
        else { BAD "URL 编码形态还原失败(真实点击就是这个形态)" }
        if ($recent -match 'DryRun skip launch') { OK "执行到启动前(已正确拦截真下载)" }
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
