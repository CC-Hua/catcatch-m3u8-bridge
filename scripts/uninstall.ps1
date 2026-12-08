<#
uninstall.ps1 - 彻底卸载：删除 catdl 协议 + 注册表指向的部署脚本 + 临时文件
运行: powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
参数:
  -KeepFiles     只删注册表，保留部署脚本文件(旧行为)
  -NoTemp        不清理 %TEMP% 下的日志/配置临时文件
  -TargetDir P   显式指定要清理的部署目录(注册表失效/测试时用)
  -SkipReg       不删注册表(测试用)
结果: 成功/失败均会有醒目提示；失败时在桌面生成 catcatch 开头的失败日志。
#>
param(
    [switch] $KeepFiles,
    [switch] $NoTemp,
    [string] $TargetDir = "",
    [switch] $SkipReg
)

$ErrorActionPreference = 'Stop'
$opName = '卸载'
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
    foreach ($r in $script:reasons) { [void]$sb.AppendLine("  - " + $r) }
    if ($script:ctx.Count -gt 0) {
        [void]$sb.AppendLine("上下文:")
        foreach ($c in $script:ctx) { [void]$sb.AppendLine("  - " + $c) }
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
        foreach ($r in $script:reasons) { Write-Host ("  原因: " + $r) -ForegroundColor Red }
        Write-FailLog
    }
}

try {
    $regKey = 'HKCU:\Software\Classes\catdl'
    $cmdKey = "$regKey\shell\open\command"
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    [void]$ctx.Add("脚本目录: " + $scriptDir)

    # ====== 1. 解析注册表指向的部署目录 ======
    $deployDir = $null
    if ($TargetDir) {
        $deployDir = $TargetDir
    } elseif (Test-Path $cmdKey) {
        $reg = Get-ItemProperty -Path $cmdKey -ErrorAction SilentlyContinue
        # 部署目录 = 默认处理器(启动器)所在目录
        $d = [string]$reg.'(default)'
        if ($d -match '^"([^"]+)"') {
            $cand = $Matches[1]
            if (Test-Path -LiteralPath $cand) { $deployDir = Split-Path -Parent $cand }
        }
        # 旧版残留：从 Target 反推
        if (-not $deployDir) {
            $t = [string]$reg.Target
            if ($t -match '(?i)-File\s+"([^"]+)"') {
                $cand = $Matches[1]
                if (Test-Path -LiteralPath $cand) { $deployDir = Split-Path -Parent $cand }
            }
        }
    }
    if (-not $deployDir) { $deployDir = $scriptDir }
    [void]$ctx.Add("部署目录: " + $deployDir)
    Write-Host ("部署目录: {0}" -f $deployDir) -ForegroundColor Cyan
    if ($deployDir -ine $scriptDir) { Write-Host "[i] 当前为源包目录，将从注册表定位的已部署副本卸载。" -ForegroundColor Yellow }

    # ====== 2. 删除注册表 ======
    if ($SkipReg) {
        Write-Host "[--] 按 -SkipReg 要求，跳过注册表删除。"
    } elseif (Test-Path $regKey) {
        try { Remove-Item -Path $regKey -Recurse -Force; Write-Host "[OK] 已删除 catdl 协议注册表键。" }
        catch { [void]$reasons.Add("删除注册表失败: " + $_.Exception.Message) }
    } else {
        Write-Host "[--] catdl 协议注册表键不存在。"
    }

    # ====== 2b. 删除通知应用标识(AUMID) ======
    $aumidKey = 'HKCU:\Software\Classes\AppUserModelId\CatCatch.XiaoyaoYixian.Bridge'
    if ($SkipReg) {
        Write-Host "[--] 按 -SkipReg 要求，跳过 AUMID 删除。"
    } elseif (Test-Path $aumidKey) {
        try { Remove-Item -Path $aumidKey -Recurse -Force; Write-Host "[OK] 已删除通知应用标识(AUMID)。" }
        catch { [void]$reasons.Add("删除 AUMID 失败: " + $_.Exception.Message) }
    }

    # ====== 3. 删除注册表指向的部署脚本 ======
    if ($KeepFiles) {
        Write-Host "[--] 按 -KeepFiles 要求，保留部署脚本文件。"
    } elseif (Test-Path -LiteralPath $deployDir) {
        $leaf = Split-Path -Leaf $deployDir
        $isOurDir = (($leaf -ieq 'catcatch') -and (Test-Path -LiteralPath (Join-Path $deployDir 'catcatch_launcher.exe')))
        if ($isOurDir) {
            try { Set-Location -Path (Split-Path -Parent $deployDir) } catch { }
            try { Remove-Item -LiteralPath $deployDir -Recurse -Force; Write-Host ("[OK] 已删除部署目录: " + $deployDir) }
            catch { [void]$reasons.Add("删除部署目录失败: " + $_.Exception.Message) }
        } else {
            $known = @(
                'catcatch_launcher.exe', 'catcatch.ico', 'downloader.path', 'port.cache',
                'deploy.ps1', 'test.ps1', 'uninstall.ps1', 'upgrade.ps1',
                '一键部署.bat', '一键卸载.bat', '一键测试.bat', '一键升级.bat',
                # 旧链残留文件（老版本升上来的机器可能还在）
                'URLProtocol.exe', 'catcatch_xyyx.ps1'
            )
            $removed = 0; $failed = 0
            foreach ($f in $known) {
                $p = Join-Path $deployDir $f
                if (Test-Path -LiteralPath $p) {
                    try { Remove-Item -LiteralPath $p -Force; $removed++ }
                    catch { $failed++; [void]$reasons.Add("删除失败: " + $f) }
                }
            }
            Write-Host ("[OK] 已从非标准目录删除 {0} 个方案文件。" -f $removed)
        }
    } else {
        Write-Host "[--] 部署目录不存在，无需删除脚本。"
    }

    # ====== 4. 清理临时文件 ======
    if ($NoTemp) {
        Write-Host "[--] 按 -NoTemp 要求，保留临时文件。"
    } else {
        $tmp = [System.IO.Path]::GetTempPath()
        $n = 0
        foreach ($pat in @('catcatch_xyyx.log', 'catcatch_*.txt')) {
            Get-ChildItem -LiteralPath $tmp -Filter $pat -File -ErrorAction SilentlyContinue |
                ForEach-Object { try { Remove-Item -LiteralPath $_.FullName -Force; $n++ } catch { } }
        }
        Write-Host ("[OK] 已清理 {0} 个临时文件。" -f $n)
    }

    if ($reasons.Count -eq 0) { Write-Result $true; exit 0 }
    else { Write-Result $false; exit 1 }
}
catch {
    [void]$reasons.Add("异常: " + $_.Exception.Message)
    Write-Result $false
    exit 1
}
