<#
deploy.ps1 - 一键部署(复制式)：把本目录脚本复制到下载器目录的 catcatch 子目录，
             注册表指向复制后的位置。因此源解压包在部署完成后即可删除。
运行: powershell -ExecutionPolicy Bypass -File .\deploy.ps1 [-ExePath "D:\path\M3U8 xxx.exe"]
结果: 成功/失败均会有醒目提示；失败时在桌面生成 catcatch 开头的失败日志。
#>
param([string] $ExePath = "")

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue

$opName = '部署'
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
    $srcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $srcCfg = Join-Path $srcDir 'downloader.path'
    [void]$ctx.Add("脚本目录: " + $srcDir)

    # 从 exe 文件版本信息提取可比较的数值键（按段加权），用于挑选版本最高的下载器。
    # 例: 1.1.1.1 -> 1001001001 ; 0.0.36.0 -> 36000000。解析失败返回 -1 排最后。
    function Get-ExeVersionKey([string] $path) {
        try {
            $raw = (Get-Item -LiteralPath $path -ErrorAction Stop).VersionInfo.FileVersion
            if (-not $raw) { return -1 }
            $nums = @()
            foreach ($p in ($raw -split '\.|,|\s')) {
                $n = 0
                if ([int]::TryParse($p, [ref]$n)) { $nums += $n } else { break }
            }
            if ($nums.Count -eq 0) { return -1 }
            while ($nums.Count -lt 4) { $nums += 0 }
            return ([int64]$nums[0] * 1000000000000 + [int64]$nums[1] * 1000000000 +
                    [int64]$nums[2] * 1000000 + [int64]$nums[3])
        } catch { return -1 }
    }

    function Find-Downloader([string] $Given) {
        if ($Given -and (Test-Path -LiteralPath $Given)) { return (Get-Item -LiteralPath $Given).FullName }
        if (Test-Path -LiteralPath $srcCfg) {
            $saved = [System.IO.File]::ReadAllText($srcCfg, [System.Text.Encoding]::UTF8).Trim()
            if ($saved -and (Test-Path -LiteralPath $saved)) { return (Get-Item -LiteralPath $saved).FullName }
        }
        # 从注册表指向的已部署副本读 downloader.path（源包重复部署时自动定位上次的 exe）
        $regCmd = 'HKCU:\Software\Classes\catdl\shell\open\command'
        $reg = Get-ItemProperty -LiteralPath $regCmd -ErrorAction SilentlyContinue
        if (-not $reg) { $reg = Get-ItemProperty -LiteralPath 'Registry::HKEY_CLASSES_ROOT\catdl\shell\open\command' -ErrorAction SilentlyContinue }
        if ($reg) {
            $t = [string]$reg.Target
            if ($t -match '(?i)-File\s+"([^"]+)"') {
                $depDir = Split-Path -Parent $Matches[1]
                $depCfg = Join-Path $depDir 'downloader.path'
                if (Test-Path -LiteralPath $depCfg) {
                    $saved = [System.IO.File]::ReadAllText($depCfg, [System.Text.Encoding]::UTF8).Trim()
                    if ($saved -and (Test-Path -LiteralPath $saved)) { return (Get-Item -LiteralPath $saved).FullName }
                }
            }
        }
        $probe = $srcDir
        for ($i = 0; $i -lt 3; $i++) {
            $c = Get-ChildItem -LiteralPath $probe -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
                 Sort-Object -Property @{ Expression = { Get-ExeVersionKey $_.FullName } }, LastWriteTime -Descending |
                 Select-Object -First 1
            if ($c) { return $c.FullName }
            $probe = Split-Path -Parent $probe
        }
        foreach ($d in (Get-PSDrive -PSProvider FileSystem).Root) {
            foreach ($sub in @('Program Files\M3U8', 'Program Files (x86)\M3U8', 'M3U8')) {
                $dir = Join-Path $d $sub
                $c = Get-ChildItem -LiteralPath $dir -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
                     Sort-Object -Property @{ Expression = { Get-ExeVersionKey $_.FullName } }, LastWriteTime -Descending |
                     Select-Object -First 1
                if ($c) { return $c.FullName }
            }
        }
        return $null
    }

    $exe = Find-Downloader $ExePath
    if (-not $exe) {
        try {
            $dlg = New-Object System.Windows.Forms.OpenFileDialog
            $dlg.Title = '请选择逍遥一仙 M3U8 下载器主程序 (M3U8*.exe)'
            $dlg.Filter = 'M3U8 下载器|M3U8*.exe|所有文件|*.*'
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { $exe = $dlg.FileName }
        } catch {
            [void]$reasons.Add("打开文件选择框失败: " + $_.Exception.Message)
        }
    }
    if (-not $exe) { throw "未找到下载器 exe。请用 -ExePath 指定 exe 路径。" }
    [void]$ctx.Add("下载器: " + $exe)

    $exeParent = Split-Path -Parent $exe
    $targetDir = Join-Path $exeParent 'catcatch'
    if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -Path $targetDir -ItemType Directory -Force | Out-Null }
    [void]$ctx.Add("部署目录: " + $targetDir)

    # 核心文件：缺失即失败。可选文件（bat 双击入口、文档）：有则复制，无则跳过不算失败。
    # GUI 部署包只含核心文件，4 个 bat 不是必须，避免误报"缺少源文件"。
    $requiredFiles = @(
        'catcatch_xyyx.ps1', 'deploy.ps1', 'uninstall.ps1', 'test.ps1', 'upgrade.ps1',
        'URLProtocol.exe', 'catcatch_launcher.exe', 'catcatch.ico'
    )
    $optionalFiles = @(
        '一键部署.bat', '一键卸载.bat', '一键测试.bat', '一键升级.bat'
    )
    $copied = 0
    foreach ($f in $requiredFiles) {
        $s = Join-Path $srcDir $f
        if (-not (Test-Path -LiteralPath $s)) { [void]$reasons.Add("缺少源文件: " + $f); continue }
        $d = Join-Path $targetDir $f
        if ([System.IO.Path]::GetFullPath($s) -ieq [System.IO.Path]::GetFullPath($d)) { continue }
        try { Copy-Item -LiteralPath $s -Destination $d -Force; $copied++ }
        catch { [void]$reasons.Add("复制失败 " + $f + ": " + $_.Exception.Message) }
    }
    foreach ($f in $optionalFiles) {
        $s = Join-Path $srcDir $f
        if (-not (Test-Path -LiteralPath $s)) { continue }
        $d = Join-Path $targetDir $f
        if ([System.IO.Path]::GetFullPath($s) -ieq [System.IO.Path]::GetFullPath($d)) { continue }
        try { Copy-Item -LiteralPath $s -Destination $d -Force; $copied++ }
        catch { [void]$reasons.Add("复制失败 " + $f + ": " + $_.Exception.Message) }
    }
    $docSrc = Split-Path -Parent $srcDir
    foreach ($doc in @('使用教程.md', '三步操作速查.md')) {
        $s = Join-Path $docSrc $doc
        if (Test-Path -LiteralPath $s) {
            try { Copy-Item -LiteralPath $s -Destination (Join-Path $targetDir $doc) -Force } catch { }
        }
    }

    $exeCfg = Join-Path $targetDir 'downloader.path'
    [System.IO.File]::WriteAllText($exeCfg, $exe, (New-Object System.Text.UTF8Encoding($true)))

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

    $urlProto = Join-Path $targetDir 'URLProtocol.exe'
    $wrapper  = Join-Path $targetDir 'catcatch_xyyx.ps1'
    $launcher = Join-Path $targetDir 'catcatch_launcher.exe'
    if (-not (Test-Path -LiteralPath $urlProto)) { throw "复制后缺少 URLProtocol.exe。" }
    if (-not (Test-Path -LiteralPath $wrapper))  { throw "复制后缺少桥接脚本。" }

    $proto = 'catdl'
    $base  = "HKCU:\Software\Classes\$proto"
    $cmdKey = "$base\shell\open\command"
    New-Item -Path $cmdKey -Force | Out-Null
    Set-ItemProperty -Path $base -Name '(default)'    -Value "URL:$proto Protocol"
    Set-ItemProperty -Path $base -Name 'URL Protocol' -Value ''
    Set-ItemProperty -Path $cmdKey -Name '(default)'  -Value ('"{0}" "%1"' -f $urlProto)
    # Target 指向无窗口启动器，由它 CreateNoWindow 拉起桥接脚本，彻底杜绝 PowerShell 弹窗。
    # 启动器缺失时回退旧方式（直连 powershell），保证兼容性。
    if (Test-Path -LiteralPath $launcher) {
        Set-ItemProperty -Path $cmdKey -Name 'Target' -Value ('"{0}" "{1}"' -f $launcher, $wrapper)
    } else {
        Set-ItemProperty -Path $cmdKey -Name 'Target' -Value ('"{0}" -NoProfile -ExecutionPolicy Bypass -File "{1}"' -f $psExe, $wrapper)
    }

    Write-Host "部署明细:"
    Write-Host ("  源目录   : {0}" -f $srcDir)
    Write-Host ("  部署目录 : {0}" -f $targetDir)
    Write-Host ("  复制文件 : {0} 个" -f $copied)
    Write-Host ("  下载器   : {0}" -f $exe)
    Write-Host "  提示: 源解压包现在可以安全删除了。" -ForegroundColor Green

    # 校验注册结果
    $check = Get-ItemProperty -Path $cmdKey -ErrorAction SilentlyContinue
    if (-not $check) { [void]$reasons.Add("注册表写入后读取失败") }
    elseif ([string]$check.Target -notmatch [regex]::Escape($wrapper)) { [void]$reasons.Add("注册表 Target 未指向部署脚本") }

    Write-Host "`n--- 部署后自检 ---" -ForegroundColor Cyan
    & $psExe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $targetDir 'test.ps1') -PanelMode
    if ($LASTEXITCODE -ne 0) { [void]$reasons.Add("部署后自检未通过 (test.ps1 退出码 $LASTEXITCODE)") }

    if ($reasons.Count -eq 0) { Write-Result $true; exit 0 }
    else { Write-Result $false; exit 1 }
}
catch {
    [void]$reasons.Add("异常: " + $_.Exception.Message)
    Write-Result $false
    exit 1
}
