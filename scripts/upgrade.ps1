<#
upgrade.ps1 - 一键升级：把本目录(新版本)的脚本同步到当前部署目录，刷新协议注册，并自动测试
运行: powershell -ExecutionPolicy Bypass -File .\upgrade.ps1
设计: 源=脚本自身所在目录(新版本配置包)；目标=注册表 catdl 当前指向的桥接脚本所在目录。
      若未安装则目标=源目录(退化为就地刷新)。
结果: 成功/失败均会有醒目提示；失败时在桌面生成 catcatch 开头的失败日志。
#>
$ErrorActionPreference = 'Stop'
$srcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$opName = '升级'
$reasons = New-Object 'System.Collections.Generic.List[string]'
$ctx = New-Object 'System.Collections.Generic.List[string]'
$logWritten = $false

function Write-FailLog {
    if ($script:logWritten) { return }
    $script:logWritten = $true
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
    [void]$sb.AppendLine("------------------------------------")
    [void]$sb.AppendLine("失败原因:")
    foreach ($r in $reasons) { [void]$sb.AppendLine("  - " + $r) }
    if ($ctx.Count -gt 0) {
        [void]$sb.AppendLine("上下文:")
        foreach ($c in $ctx) { [void]$sb.AppendLine("  - " + $c) }
    }
    try {
        [System.IO.File]::WriteAllText($path, $sb.ToString(), (New-Object System.Text.UTF8Encoding($true)))
        Write-Host ("  失败日志: " + $path) -ForegroundColor Yellow
    } catch {
        Write-Host ("  [警告] 无法写入失败日志: " + $_.Exception.Message) -ForegroundColor Yellow
    }
}

function Write-Result([bool] $ok) {
    if ($ok) {
        Write-Host ""
        Write-Host ("========== {0}成功 ==========" -f $opName) -ForegroundColor Green
    } else {
        Write-Host ""
        Write-Host ("========== {0}失败 ==========" -f $opName) -ForegroundColor Red
        foreach ($r in $reasons) { Write-Host ("  原因: " + $r) -ForegroundColor Red }
        Write-FailLog
    }
}

try {
    [void]$ctx.Add("源目录: " + $srcDir)
    # --- 定位当前部署目录 ---
    $targetDir = $srcDir
    $reg = Get-ItemProperty -Path 'HKCU:\Software\Classes\catdl\shell\open\command' -ErrorAction SilentlyContinue
    if (-not $reg) {
        $reg = Get-ItemProperty -Path 'Registry::HKEY_CLASSES_ROOT\catdl\shell\open\command' -ErrorAction SilentlyContinue
    }
    if ($reg) {
        $t = [string]$reg.Target
        if ($t -match '(?i)-File\s+"([^"]+)"') {
            $cur = $Matches[1]
            if (Test-Path -LiteralPath $cur) { $targetDir = Split-Path -Parent $cur }
        }
    }
    [void]$ctx.Add("部署目录: " + $targetDir)
    Write-Host ("源目录   : " + $srcDir)
    Write-Host ("部署目录 : " + $targetDir)
    if ($targetDir -ine $srcDir) { Write-Host ("[i] 当前为源包目录，将把新版本同步到已部署副本: " + $targetDir) -ForegroundColor Yellow }
    else { Write-Host ("[i] 当前即部署目录，就地刷新: " + $targetDir) -ForegroundColor Cyan }

    # --- 同步文件(源 -> 部署目录)。downloader.path 不覆盖 ---
    # 核心文件缺失即失败；bat 双击入口为可选（GUI 部署包不含 bat，缺了不算失败）。
    $requiredFiles = @(
        'catcatch_xyyx.ps1', 'deploy.ps1', 'uninstall.ps1', 'test.ps1', 'upgrade.ps1',
        'URLProtocol.exe', 'catcatch_launcher.exe', 'catcatch.ico'
    )
    $optionalFiles = @(
        '一键部署.bat', '一键卸载.bat', '一键测试.bat', '一键升级.bat'
    )
    $copied = 0
    foreach ($f in ($requiredFiles + $optionalFiles)) {
        $s = Join-Path $srcDir $f
        if (-not (Test-Path -LiteralPath $s)) {
            if ($requiredFiles -contains $f) { [void]$reasons.Add("缺少源文件: " + $f) }
            continue
        }
        $d = Join-Path $targetDir $f
        if ([System.IO.Path]::GetFullPath($s) -ieq [System.IO.Path]::GetFullPath($d)) { continue }
        try {
            $tmp = "$d.new"
            Copy-Item -LiteralPath $s -Destination $tmp -Force
            Move-Item -LiteralPath $tmp -Destination $d -Force
            $copied++
        }
        catch { [void]$reasons.Add("复制失败 " + $f + ": " + $_.Exception.Message) }
    }
    # 文档也同步
    $docSrc = Split-Path -Parent $srcDir
    foreach ($doc in @('使用教程.md', '三步操作速查.md')) {
        $s = Join-Path $docSrc $doc
        if (Test-Path -LiteralPath $s) {
            try { Copy-Item -LiteralPath $s -Destination (Join-Path $targetDir $doc) -Force } catch { }
        }
    }
    Write-Host ("已同步 {0} 个文件。" -f $copied) -ForegroundColor Green

    # --- 探测 PowerShell ---
    $psExe = $null
    # 优先系统自带 PowerShell 5.1（稳定，规避 pwsh7 偶发 CLR 崩溃）；无则回退 pwsh
    $sys51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $sys51) { $psExe = $sys51 }
    else {
        foreach ($name in @('pwsh.exe', 'powershell.exe')) {
            $cmd = Get-Command $name -ErrorAction SilentlyContinue
            if ($cmd) { $psExe = $cmd.Source; break }
        }
    }
    if (-not $psExe) { throw "未找到 PowerShell。" }
    [void]$ctx.Add("PowerShell: " + $psExe)

    # --- 刷新部署注册(用部署目录的 deploy.ps1) ---
    Write-Host "`n--- 刷新部署注册 ---" -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $targetDir 'deploy.ps1')
    if ($LASTEXITCODE -ne 0) { [void]$reasons.Add("刷新部署失败 (deploy.ps1 退出码 $LASTEXITCODE)") }

    # --- 升级后自动测试 ---
    Write-Host "`n--- 升级后自检 ---" -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $targetDir 'test.ps1') -PanelMode
    if ($LASTEXITCODE -ne 0) { [void]$reasons.Add("升级后自检未通过 (test.ps1 退出码 $LASTEXITCODE)") }

    if ($reasons.Count -eq 0) { Write-Result $true; exit 0 }
    else { Write-Result $false; exit 1 }
}
catch {
    [void]$reasons.Add("异常: " + $_.Exception.Message)
    Write-Result $false
    exit 1
}
