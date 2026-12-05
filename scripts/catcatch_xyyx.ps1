<#
catcatch_xyyx.ps1 - 猫抓(Cat-Catch) -> 逍遥一仙 M3U8批量下载器 桥接脚本
由 URLProtocol 通过自定义协议 catdl 调用。
流程: 接收 url/title -> 生成 GBK 配置内容 -> 确保下载器运行 -> HTTP 静默推送。
不使用自定义协议头(#HEAD)，referer 不传给下载器。
下载目录使用下载器内置默认值(与 exe 同级的 output)，脚本不指定 #OUT。
#>
param(
    [Parameter(Position = 0)] [string] $Url = "",
    [Parameter(Position = 1)] [string] $Referer = "",
    [Parameter(Position = 2)] [string] $Title = "",
    [switch] $DryRun,
    [switch] $CatCatchTest
)

$ErrorActionPreference = "Stop"

# ====== 气泡程序集预加载：启动时即加载，气泡调用时零等待 ======
# (加载失败不影响主流程，Show-Balloon 内部有兜底)
try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
} catch { }

# ====== 自隐藏控制台窗口 ======
# 经 catdl 协议由 URLProtocol 拉起时，注册表 -WindowStyle Hidden 未必被正确传递；
# 脚本启动后主动隐藏自身控制台窗口（DryRun/CatCatchTest 不动，便于测试观察）。
if (-not ($DryRun -or $CatCatchTest)) {
    try {
        if (-not ("Win32Hide" -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Win32Hide {
    [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
'@
        }
        $h = [Win32Hide]::GetConsoleWindow()
        if ($h -ne [IntPtr]::Zero) { [void][Win32Hide]::ShowWindow($h, 0) }  # 0=SW_HIDE
    } catch { }
}
# ==================================

# ====== 路径: 优先读部署时记录的 downloader.path，再回退向上探测 ======
$exeDir = Split-Path -Parent $PSScriptRoot
$Downloader = $null
$exeCfg = Join-Path $PSScriptRoot 'downloader.path'
if (Test-Path -LiteralPath $exeCfg) {
    try {
        $saved = [System.IO.File]::ReadAllText($exeCfg, [System.Text.Encoding]::UTF8).Trim()
        if ($saved -and (Test-Path -LiteralPath $saved)) {
            $Downloader = $saved
            $exeDir = Split-Path -Parent $saved
        }
    } catch { }
}
if (-not $Downloader) {
    # 与 deploy.ps1 一致：按 exe 文件版本数值最高挑选（而非文件名/修改时间）
    function Get-ExeVersionKey([string] $path) {
        try {
            $raw = (Get-Item -LiteralPath $path -ErrorAction Stop).VersionInfo.FileVersion
            if (-not $raw) { return -1 }
            $nums = @()
            foreach ($pp in ($raw -split '\.|,|\s')) {
                $n = 0; if ([int]::TryParse($pp, [ref]$n)) { $nums += $n } else { break }
            }
            if ($nums.Count -eq 0) { return -1 }
            while ($nums.Count -lt 4) { $nums += 0 }
            return ([int64]$nums[0]*1000000000000 + [int64]$nums[1]*1000000000 + [int64]$nums[2]*1000000 + [int64]$nums[3])
        } catch { return -1 }
    }
    $probe = $PSScriptRoot
    for ($i = 0; $i -lt 3; $i++) {
        $cand = Get-ChildItem -LiteralPath $probe -Filter 'M3U8*.exe' -File -ErrorAction SilentlyContinue |
                Sort-Object -Property @{ Expression = { Get-ExeVersionKey $_.FullName } }, LastWriteTime -Descending |
                Select-Object -First 1
        if ($cand) { $Downloader = $cand.FullName; $exeDir = $probe; break }
        $probe = Split-Path -Parent $probe
    }
}
if (-not $Downloader) { $Downloader = Join-Path $exeDir 'M3U8 V1.4.8 0508.exe' }
$LogFile = Join-Path $env:TEMP 'catcatch_xyyx.log'
# 部署目录 = 桥接脚本所在目录（deploy.ps1 部署时脚本就在部署目录）
$DeployDir = $PSScriptRoot
# ======================================================================

function Write-Log([string] $msg) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    try {
        if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
            Move-Item -LiteralPath $LogFile -Destination "$LogFile.1" -Force
        }
    } catch { }
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 } catch { }
    Write-Host $line
}

# 快速 TCP 探测：150ms 内连不上即视为无监听，比 HTTP 超时(2s)快一个数量级
function Test-PortOpen([int] $p) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $r = $c.BeginConnect('127.0.0.1', $p, $null, $null)
        $ok = $r.AsyncWaitHandle.WaitOne(150)
        if ($ok -and $c.Connected) { $c.Close(); return $true }
        $c.Close()
    } catch { }
    return $false
}

# 探测下载器 HTTP 接口端口(默认8787，被占用会顺延)。返回首个可用端口，否则 0。
# 先 TCP 快筛(每端口≈150ms)，再对有监听的端口做 HTTP 校验，总耗时远小于旧版。
function Find-DownloaderPort {
    foreach ($p in 8787..8790) {
        if (-not (Test-PortOpen $p)) { continue }
        try {
            $r = Invoke-RestMethod -Uri ("http://127.0.0.1:{0}/info" -f $p) -TimeoutSec 2 -ErrorAction Stop
            if ($null -ne $r -and $r.ver) { return $p }
        } catch { }
    }
    return 0
}

# ====== 托盘气泡 / 桌面失败日志 / 统一收尾 ======
# 气泡与失败日志在 DryRun / CatCatchTest 下静默；由 Finish 统一决定是否触发。

# ====== AUMID：让 Toast 标题栏显示"猫抓调用M3U8批量下载器"+ 应用图标 ======
# Windows 的 Toast 标题栏图标取自 AUMID 注册表映射，而非 NotifyIcon.BalloonTipIcon。
# 若进程 AUMID 未设置，系统会按进程名(Windows PowerShell 5.1)生成临时 AUMID，
# 并可能沿用历史遗留的图标(如红叉)。显式注册本应用 AUMID 即可彻底规避。
$Aumid = 'CatCatch.XiaoyaoYixian.Bridge'
$AppIconFile = Join-Path $DeployDir 'catcatch.ico'

function Initialize-AppIdentity {
    try {
        $key = 'HKCU:\Software\Classes\AppUserModelId\' + $Aumid
        $hasIcon = Test-Path -LiteralPath $AppIconFile
        $needWrite = $true
        if (Test-Path -LiteralPath $key) {
            $cur = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
            if ($cur -and $cur.DisplayName -eq '猫抓调用M3U8批量下载器' -and
                (-not $hasIcon -or $cur.IconUri -eq $AppIconFile)) {
                $needWrite = $false
            }
        }
        if ($needWrite) {
            if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
            Set-ItemProperty -LiteralPath $key -Name 'DisplayName' -Value '猫抓调用M3U8批量下载器' -Type String -Force
            if ($hasIcon) { Set-ItemProperty -LiteralPath $key -Name 'IconUri' -Value $AppIconFile -Type String -Force }
        }
        if (-not ('AppUserModelIdNative' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AppUserModelIdNative {
    [DllImport("shell32.dll", SetLastError=true)]
    public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string AppID);
}
'@
        }
        [void][AppUserModelIdNative]::SetCurrentProcessExplicitAppUserModelID($Aumid)
    } catch { }
}

function Show-Balloon([string] $title, [string] $text, [string] $kind) {
    if ($DryRun -or $CatCatchTest) { return }
    Initialize-AppIdentity

    # 主方案(Win10/11)：WinRT 原生 Toast + 主动 Hide。
    # 原因：NotifyIcon.ShowBalloonTip 在 Win11 会转成系统 Toast，timeout 参数被忽略、
    #       固定显示约5秒；只有 WinRT 的 Hide() 能精确控制为1秒。
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $tpl = [Windows.UI.Notifications.ToastTemplateType]::ToastText02
        $xml = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent($tpl)
        $nodes = $xml.GetElementsByTagName('text')
        $nodes.Item(0).AppendChild($xml.CreateTextNode($title)) | Out-Null
        $nodes.Item(1).AppendChild($xml.CreateTextNode($text)) | Out-Null
        $toast = New-Object Windows.UI.Notifications.ToastNotification($xml)
        $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($Aumid)
        $notifier.Show($toast)
        Start-Sleep -Milliseconds 2000
        $notifier.Hide($toast)
        Write-Log 'toast shown via WinRT (2s)'
        return
    } catch {
        Write-Log ("WinRT toast failed, fallback to NotifyIcon: " + $_.Exception.Message)
    }

    # 兜底：老方案 NotifyIcon（WinRT 不可用时的老系统）
    try {
        if (-not ("System.Windows.Forms.NotifyIcon" -as [type])) {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        }
        $ni = New-Object System.Windows.Forms.NotifyIcon
        if ($kind -eq 'error') {
            $ni.Icon = [System.Drawing.SystemIcons]::Error
            $ni.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Error
        } elseif ($kind -eq 'warning') {
            $ni.Icon = [System.Drawing.SystemIcons]::Warning
            $ni.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Warning
        } else {
            $ni.Icon = [System.Drawing.SystemIcons]::Information
            $ni.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Info
        }
        $ni.BalloonTipTitle = $title
        $ni.BalloonTipText = $text
        $ni.Visible = $true
        $ni.ShowBalloonTip(5000)
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 200
        [System.Windows.Forms.Application]::DoEvents()
        $ni.Visible = $false
        $ni.Dispose()
    } catch { }
}

# 失败原因自动补全：key -> (原因/说明/建议)。Finish 传入的 why 若命中 key 则展开为完整说明。
$FailReasonMap = @{
    '链接为空'          = @{ Detail = '猫抓传来的链接参数为空，可能是扩展参数模板配置不正确。';
                             Fix    = '检查猫抓"调用程序"参数模板是否为 catdl:"${url}" 开头的完整模板，并重新保存。' }
    '链接协议'          = @{ Detail = '猫抓传来的链接不是 http/https 开头（如 ftp://、blob: 等），下载器不支持。';
                             Fix    = '在猫抓中只对 http/https 资源启用"调用程序"，或确认页面链接类型后重试。' }
    '下载器不存在'      = @{ Detail = '配置记录的 M3U8 下载器 exe 路径已失效（文件被移动、重命名或删除）。';
                             Fix    = '到面板点"一键部署"，重新选择下载器 exe；或把下载器放回原位置。' }
    'HTTP 接口不可用'   = @{ Detail = '下载器 exe 已启动，但其 HTTP 接口(端口8787~8790)长时间未就绪，可能被安全软件拦截或端口被占满。';
                             Fix    = '检查安全软件是否拦截了 M3U8 下载器；重启下载器后再试；必要时用"一键部署"重新部署。' }
    '推送返回异常'      = @{ Detail = '任务已发到下载器 HTTP 接口，但下载器未返回成功确认，可能是任务格式不被当前版本支持。';
                             Fix    = '确认下载器为 v1.4.8 及以上版本；查看 %TEMP%\catcatch_xyyx.log 中 push response 的具体返回。' }
    '运行异常'          = @{ Detail = '桥接脚本执行过程中发生未预期的异常。';
                             Fix    = '查看 %TEMP%\catcatch_xyyx.log 尾部 EXCEPTION 行的具体错误信息。' }
}
function Get-FailReason([string] $why) {
    foreach ($k in $FailReasonMap.Keys) {
        if ($why -like ("*" + $k + "*")) {
            $m = $FailReasonMap[$k]
            return ($m.Detail + "`r`n      建议: " + $m.Fix)
        }
    }
    return $why
}

function Write-CallFailLog([string] $reason) {
    if ($DryRun -or $CatCatchTest) { return }
    try {
        # 单文件累积日志：固定文件名，失败记录逐条追加，以时间戳分隔
        $dir = $DeployDir
        if (-not (Test-Path -LiteralPath $dir)) { $dir = [Environment]::GetFolderPath('Desktop') }
        $f = Join-Path $dir 'catcatch_调用失败.log'
        $now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $isNew = -not (Test-Path -LiteralPath $f)
        $lines = @()
        if ($isNew) { $lines += '猫抓调用逍遥一仙 - 调用失败日志 (累积)' }
        $lines += ''
        $lines += ('==================== {0} ====================' -f $now)
        $lines += ('机器    : ' + $env:COMPUTERNAME)
        $lines += ('Url     : ' + $Url)
        $lines += ('Title   : ' + $Title)
        $lines += ('下载器  : ' + $Downloader)
        $lines += ('失败原因: ' + (Get-FailReason $reason))
        # StreamWriter 追加模式(UTF8)，内容叠加不清空
        $sw = New-Object System.IO.StreamWriter($f, $true, (New-Object System.Text.UTF8Encoding($false)))
        try { foreach ($ln in $lines) { $sw.WriteLine($ln) } } finally { $sw.Dispose() }
        Write-Log ("失败日志: " + $f)
    } catch { }
}

# 推送响应三字段校验：stat=true 且 message=success 且 code=0(或旧版无code字段)才算成功。
# 单层校验 stat 可能误判"接受但随后失败"的情况；老版本无 code 字段时按兼容处理。
function Test-PushOk($resp) {
    if ($null -eq $resp) { return $false }
    $statRaw = [string]$resp.stat
    $statOk  = ($statRaw -ieq 'true') -or ($statRaw -eq '1')
    $msgOk   = ([string]$resp.message -ieq 'success')
    $codeOk  = ($null -eq $resp.code) -or ([string]$resp.code -eq '0')
    return ($statOk -and $msgOk -and $codeOk)
}

# 启用下载器"分片忽略失败"：#NFAIL,1 是持续生效的配置命令(与#HEAD/#OUT同类)，
# 不产生下载任务；只在脚本新拉起下载器时推送一次，已运行的下载器保留用户手动设置。
function Enable-IgnoreFailedParts([int] $p) {
    $uri = ("http://127.0.0.1:{0}/" -f $p)
    try {
        # 配置命令为纯 ASCII，直接模式2原文推送(type=2，无需base64/GBK)
        $r = Invoke-RestMethod -Uri $uri -Method POST -Body @{ data = '#NFAIL,1'; type = 2 } -TimeoutSec 5 -ErrorAction Stop
        if (Test-PushOk $r) {
            Write-Log 'config #NFAIL,1 applied (分片忽略失败已启用)'
            return $true
        }
        Write-Log ("config #NFAIL not accepted: " + ($r | ConvertTo-Json -Compress))
    } catch {
        Write-Log ("config #NFAIL error: " + $_.Exception.Message)
    }
    return $false
}

# 统一收尾：-fail 写桌面失败日志+弹失败气泡；否则弹成功气泡；-silent 完全静默。
# 注意：Finish 内的气泡会等待约 1.5 秒（远小于互斥锁 5 秒 WaitOne），不影响批量推送。
function Finish([int] $code, [string] $why = '', [switch] $fail, [switch] $silent) {
    if (-not ($DryRun -or $CatCatchTest -or $silent)) {
        if ($fail) {
            Write-CallFailLog $why
            Show-Balloon '猫抓调用M3U8批量下载器 - 调用失败' $why 'error'
        } else {
            Show-Balloon '猫抓调用M3U8批量下载器' '调用成功，任务已推送到下载器' 'info'
        }
    }
    exit $code
}
# =========================================================

try {
    Write-Log '=== invoke ==='
    Write-Log "Url=$Url"
    Write-Log "Referer=$Referer (忽略: 不使用自定义协议头)"
    Write-Log "Title=$Title"

    if ($CatCatchTest) {
        Write-Host "TEST 目标: $Downloader"
        Write-Host "TEST 参数: Url=$Url ; Title=$Title (Referer 忽略)"
        Finish 0 -silent
    }

    if ([string]::IsNullOrWhiteSpace($Url)) { Write-Log 'ERROR url empty'; Finish 1 '链接为空(Url empty)' -fail }
    if ($Url -notmatch '^https?://') { Write-Log 'ERROR bad scheme'; Finish 2 '链接协议不是 http/https' -fail }
    $Url = $Url -replace "[`r`n`t]", ''
    $Url = $Url -replace ',', '%2C'
    if (-not (Test-Path -LiteralPath $Downloader)) { Write-Log "ERROR downloader missing: $Downloader"; Finish 1 "下载器不存在: $Downloader" -fail }

    $gbk = [System.Text.Encoding]::GetEncoding(936)

    # 文件名: 优先用页面标题, 清洗非法字符与逗号(逗号会破坏 文件名,链接 的分隔), 空则回退时间戳
    $fileName = $Title
    if (-not [string]::IsNullOrWhiteSpace($fileName)) {
        $fileName = $fileName -replace '[\\/:*?"<>|,\r\n\t]', '_'
        $fileName = $fileName.Trim().TrimEnd('.', ' ')
    }
    if ([string]::IsNullOrWhiteSpace($fileName)) {
        $fileName = 'catcatch_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff')
    }
    if ($fileName.Length -gt 120) { $fileName = $fileName.Substring(0, 120) }
    Write-Log "FileName=$fileName"

    # 配置内容: 只有任务行(不写 #HEAD、不写 #OUT, 下载目录走下载器默认 output)
    $content = $fileName + ',' + $Url
    Write-Log ("content=" + $content)

    if ($DryRun) { Write-Log 'DryRun skip launch'; Finish 0 -silent }

    $mtx = New-Object System.Threading.Mutex($false, 'Local\CatchDlBridge')
    $locked = $false
    $gateCode = 0; $gateWhy = ''; $gateFail = $false; $gateSilent = $false
    try {
        $locked = $mtx.WaitOne(5000)
        if (-not $locked) { Write-Log 'busy: skip'; $gateSilent = $true; $gateCode = 0 }

        if (-not $gateSilent) {
            # 1) 确保下载器运行: 探测端口, 未运行则启动 exe 并等待接口就绪
            $port = Find-DownloaderPort
            if ($port -eq 0) {
                Write-Log 'downloader not running, starting it...'
                Start-Process -FilePath $Downloader -WorkingDirectory $exeDir
                for ($i = 0; $i -lt 50; $i++) {
                    Start-Sleep -Milliseconds 200
                    $port = Find-DownloaderPort
                    if ($port -gt 0) { break }
                }
                if ($port -eq 0) {
                    Write-Log 'ERROR downloader started but HTTP port not reachable'
                    $gateCode = 1; $gateWhy = '下载器已启动但 HTTP 接口不可用'; $gateFail = $true
                } else {
                    Write-Log ("downloader ready on port {0}" -f $port)
                    # 脚本新拉起下载器 → 自动启用"分片忽略失败"(#NFAIL,1)
                    Enable-IgnoreFailedParts $port | Out-Null
                }
            } else {
                Write-Log ("downloader already running on port {0}" -f $port)
            }

            # 2) HTTP 静默推送任务(不唤起窗口)
            # 模式1(data=base64(GBK))为默认；失败则自动降级模式2(data=原文 + type=2)。
            if (-not $gateFail) {
                $uri = ("http://127.0.0.1:{0}/" -f $port)
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $b64 = [Convert]::ToBase64String($gbk.GetBytes($content))
                $resp = $null
                $usedMode = 1

                # --- 模式1：默认通道 ---
                try {
                    $resp = Invoke-RestMethod -Uri $uri -Method POST -Body @{ data = $b64 } -TimeoutSec 8 -ErrorAction Stop
                } catch {
                    Write-Log ("mode1 error: " + $_.Exception.Message)
                }

                # --- 降级：模式2（原文 + type=2，自动判断编码，兼容老版本） ---
                if (-not (Test-PushOk $resp)) {
                    Write-Log ("mode1 not accepted, fallback to mode2: " + ($resp | ConvertTo-Json -Compress))
                    $resp = $null
                    $usedMode = 2
                    try {
                        $resp = Invoke-RestMethod -Uri $uri -Method POST -Body @{ data = $content; type = 2 } -TimeoutSec 8 -ErrorAction Stop
                    } catch {
                        Write-Log ("mode2 error: " + $_.Exception.Message)
                    }
                }

                $sw.Stop()
                if (Test-PushOk $resp) {
                    Write-Log ("pushed via HTTP port {0} mode={1} in {2}ms (silent, no window)" -f $port, $usedMode, $sw.ElapsedMilliseconds)
                    $gateCode = 0
                } else {
                    Write-Log ("push both modes failed: " + ($resp | ConvertTo-Json -Compress))
                    $gateCode = 1; $gateWhy = '推送返回异常(两种模式均未确认任务)'; $gateFail = $true
                }
            }
        }
    } finally {
        if ($locked) { $mtx.ReleaseMutex() }
        $mtx.Dispose()
    }
    # 锁已释放、退出 try/finally 后再弹气泡，避免 finally 清理导致气泡丢失
    Finish $gateCode $gateWhy -fail:$gateFail -silent:$gateSilent
}
catch {
    Write-Log ('EXCEPTION ' + $_.Exception.Message)
    Finish 1 ('运行异常: ' + $_.Exception.Message) -fail
}
