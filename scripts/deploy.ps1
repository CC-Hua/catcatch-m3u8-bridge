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

    # 目录里挑下载器（与启动器 PickDownloader 完全一致）：M3U8.exe 优先，
    # 否则取该目录里最新的 M3U8*.exe（按修改时间，同时间比版本号）。
    function Pick-InDir([string] $dir) {
        if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { return $null }
        $plain = Join-Path $dir 'M3U8.exe'
        if (Test-Path -LiteralPath $plain) { return (Get-Item -LiteralPath $plain).FullName }
        $c = Get-ChildItem -LiteralPath $dir -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
             Sort-Object -Property LastWriteTime, @{ Expression = { Get-ExeVersionKey $_.FullName } } -Descending |
             Select-Object -First 1
        if ($c) { return $c.FullName }
        return $null
    }

    function Find-Downloader([string] $Given) {
        if ($Given -and (Test-Path -LiteralPath $Given)) { return (Get-Item -LiteralPath $Given).FullName }
        if (Test-Path -LiteralPath $srcCfg) {
            $saved = [System.IO.File]::ReadAllText($srcCfg, [System.Text.Encoding]::UTF8).Trim()
            if ($saved) {
                $picked = Pick-InDir (Split-Path -Parent $saved)
                if ($picked) { return $picked }
                if (Test-Path -LiteralPath $saved) { return (Get-Item -LiteralPath $saved).FullName }
            }
        }
        # 从注册表指向的已部署副本读 downloader.path（源包重复部署时自动定位上次的 exe）
        $regCmd = 'HKCU:\Software\Classes\catdl\shell\open\command'
        $reg = Get-ItemProperty -LiteralPath $regCmd -ErrorAction SilentlyContinue
        if (-not $reg) { $reg = Get-ItemProperty -LiteralPath 'Registry::HKEY_CLASSES_ROOT\catdl\shell\open\command' -ErrorAction SilentlyContinue }
        if ($reg) {
            $depDir = $null
            $d0 = [string]$reg.'(default)'
            if ($d0 -match '^\s*"([^"]+)"') { $depDir = Split-Path -Parent $Matches[1] }
            if (-not $depDir) {
                $t = [string]$reg.Target
                if ($t -match '(?i)-File\s+"([^"]+)"') { $depDir = Split-Path -Parent $Matches[1] }
            }
            if ($depDir) {
                $depCfg = Join-Path $depDir 'downloader.path'
                if (Test-Path -LiteralPath $depCfg) {
                    $saved = [System.IO.File]::ReadAllText($depCfg, [System.Text.Encoding]::UTF8).Trim()
                    if ($saved) {
                        $picked = Pick-InDir (Split-Path -Parent $saved)
                        if ($picked) { return $picked }
                        if (Test-Path -LiteralPath $saved) { return (Get-Item -LiteralPath $saved).FullName }
                    }
                }
            }
        }
        $probe = $srcDir
        for ($i = 0; $i -lt 3; $i++) {
            $c = Pick-InDir $probe
            if ($c) { return $c }
            $probe = Split-Path -Parent $probe
        }
        foreach ($d in (Get-PSDrive -PSProvider FileSystem).Root) {
            foreach ($sub in @('Program Files\M3U8', 'Program Files (x86)\M3U8', 'M3U8')) {
                $c = Pick-InDir (Join-Path $d $sub)
                if ($c) { return $c }
            }
        }
        return $null
    }

    # 复制失败时补充可执行的排查建议（"访问被拒绝"通常不是脚本本身的问题）
    function Add-CopyFailureAdvice([string]$file, [string]$dest, [System.Exception]$ex) {
        $dir = Split-Path -Parent $dest
        $denied = ($ex -is [System.UnauthorizedAccessException]) -or ($ex.Message -match '拒绝访问|Access is denied|being used|正由另一进程')
        $dirWritable = $false
        try {
            $probe = Join-Path $dir ('.cc_write_test_' + [guid]::NewGuid().ToString('N'))
            [System.IO.File]::WriteAllText($probe, 'x')
            Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
            $dirWritable = $true
        } catch { }
        if ($file -ieq 'catcatch_launcher.exe') {
            $procs = @(Get-Process -Name 'catcatch_launcher' -ErrorAction SilentlyContinue)
            if ($procs.Count -gt 0) {
                [void]$reasons.Add("  -> 检测到 catcatch_launcher.exe 正在运行，请等通知气泡消失（约 4 秒）或结束该进程后重试")
            }
        }
        if (Test-Path -LiteralPath $dest) {
            try {
                $attr = (Get-Item -LiteralPath $dest -Force).Attributes
                if (($attr -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    [void]$reasons.Add("  -> 目标文件带只读属性，请右键属性去掉只读后重试")
                }
            } catch { }
        }
        if (-not $dirWritable) {
            [void]$reasons.Add("  -> 部署目录没有写入权限：请右键面板选「以管理员身份运行」再部署，或把下载器放到可写目录（不要放 Program Files 下）")
        } elseif ($denied) {
            [void]$reasons.Add("  -> 目录可写但仍被拒：多半是杀毒软件（360/腾讯管家/火绒/Defender）拦截了 exe 创建，请暂时退出杀软或把该目录加入白名单后重试")
        }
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

    # 部署目录只放"调用即所需"的最小集合：启动器 + 图标（downloader.path 单独写）。
    # 四个操作脚本、bat 入口、文档全部留在面板 exe 内（运行时释放到 %TEMP%），不再往这里铺。
    $requiredFiles = @(
        'catcatch_launcher.exe', 'catcatch.ico'
    )
    $copied = 0
    $copyFailed = $false
    foreach ($f in $requiredFiles) {
        $s = Join-Path $srcDir $f
        if (-not (Test-Path -LiteralPath $s)) { [void]$reasons.Add("缺少源文件: " + $f); $copyFailed = $true; continue }
        $d = Join-Path $targetDir $f
        if ([System.IO.Path]::GetFullPath($s) -ieq [System.IO.Path]::GetFullPath($d)) { continue }
        try { Copy-Item -LiteralPath $s -Destination $d -Force; $copied++ }
        catch {
            $ex = $_.Exception
            [void]$reasons.Add("复制失败 " + $f + ": " + $ex.Message)
            Add-CopyFailureAdvice $f $d $ex
            $copyFailed = $true
        }
    }

    $launcher = Join-Path $targetDir 'catcatch_launcher.exe'
    if ($copyFailed) {
        # 复制失败就直接收尾：不再往下写注册表/自检，也不抛"复制后缺少..."这类误导性的二次错误
        Write-Result $false
        exit 1
    }
    if (-not (Test-Path -LiteralPath $launcher)) {
        [void]$reasons.Add("部署目录缺少 catcatch_launcher.exe（唯一协议处理器，不可缺失），请重新运行一键部署")
        Write-Result $false
        exit 1
    }

    $exeCfg = Join-Path $targetDir 'downloader.path'
    try { [System.IO.File]::WriteAllText($exeCfg, $exe, (New-Object System.Text.UTF8Encoding($true))) }
    catch {
        $ex = $_.Exception
        [void]$reasons.Add("写入 downloader.path 失败: " + $ex.Message)
        Add-CopyFailureAdvice 'downloader.path' $exeCfg $ex
        Write-Result $false
        exit 1
    }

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


    # 部署目录瘦身：旧链(中转+桥接脚本)与历史脚本副本全部就地清掉，只留调用所需文件
    if ([System.IO.Path]::GetFullPath($srcDir) -ine [System.IO.Path]::GetFullPath($targetDir)) {
        $stale = @(
            'URLProtocol.exe', 'catcatch_xyyx.ps1',
            'deploy.ps1', 'test.ps1', 'upgrade.ps1', 'uninstall.ps1',
            '一键部署.bat', '一键测试.bat', '一键升级.bat', '一键卸载.bat',
            '使用教程.md', '三步操作速查.md'
        )
        foreach ($old in $stale) {
            $p = Join-Path $targetDir $old
            if (Test-Path -LiteralPath $p) {
                try { Remove-Item -LiteralPath $p -Force; Write-Host ("  已清除部署目录残留: " + $old) -ForegroundColor DarkGray }
                catch { [void]$reasons.Add("清除残留失败 " + $old + ": " + $_.Exception.Message) }
            }
        }
    }

    $proto = 'catdl'
    $base  = "HKCU:\Software\Classes\$proto"
    $cmdKey = "$base\shell\open\command"
    New-Item -Path $cmdKey -Force | Out-Null
    Set-ItemProperty -Path $base -Name '(default)'    -Value "URL:$proto Protocol"
    Set-ItemProperty -Path $base -Name 'URL Protocol' -Value ''
    # 默认值 = 系统真正调用的处理器：启动器自己解析整条协议串，无中转进程
    Set-ItemProperty -Path $cmdKey -Name '(default)' -Value ('"{0}" "%1"' -f $launcher)
    # 旧链遗留的 Target 一并清掉：现在没有任何调用依赖它
    if ($null -ne (Get-ItemProperty -Path $cmdKey -ErrorAction SilentlyContinue).Target) {
        Remove-ItemProperty -Path $cmdKey -Name 'Target' -Force -ErrorAction SilentlyContinue
        Write-Host "  已清除旧链注册表项: Target" -ForegroundColor DarkGray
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
    elseif ([string]$check.'(default)' -notmatch [regex]::Escape($launcher)) { [void]$reasons.Add("注册表默认值未指向启动器") }

    Write-Host "`n--- 部署后自检 ---" -ForegroundColor Cyan
    # 自检脚本不落在部署目录，直接跑本脚本身边的副本（面板运行时即 %TEMP% 里的释放副本）
    $selfTest = Join-Path $srcDir 'test.ps1'
    if (Test-Path -LiteralPath $selfTest) {
        & $psExe -NoProfile -ExecutionPolicy Bypass -File $selfTest -PanelMode
        if ($LASTEXITCODE -ne 0) { [void]$reasons.Add("部署后自检未通过 (test.ps1 退出码 $LASTEXITCODE)") }
    } else {
        [void]$reasons.Add("缺少源文件: test.ps1（无法自检）")
    }

    if ($reasons.Count -eq 0) { Write-Result $true; exit 0 }
    else { Write-Result $false; exit 1 }
}
catch {
    [void]$reasons.Add("异常: " + $_.Exception.Message)
    Write-Result $false
    exit 1
}
