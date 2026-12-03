# build.ps1 - 一键编译 + 按版本号命名 + 打交付 zip
# 版本号唯一来源: Program.cs 的 VERSION 常量。文件名与 zip 名自动跟随，避免手工改漏。
# 用法: 在本脚本所在目录运行 powershell -ExecutionPolicy Bypass -File .\build.ps1
$ErrorActionPreference = 'Stop'
$proj = Split-Path -Parent $MyInvocation.MyCommand.Path
$work = $proj
$csc  = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }

# 1) 读取版本号
$m = Select-String -LiteralPath (Join-Path $proj 'Program.cs') -Pattern 'VERSION\s*=\s*"([\d\.]+)"'
if (-not $m) { throw '未能在 Program.cs 中找到 VERSION 常量' }
$ver = $m.Matches[0].Groups[1].Value
$baseName = "猫抓调用M3U8批量下载器v$ver"
Write-Host "版本: v$ver   目标: $baseName.exe"

# 2) 编译到 _build（build.rsp 采用相对路径，csc 以 $proj 为当前目录解析）
$build = Join-Path $proj '_build'
New-Item -ItemType Directory -Path $build -Force | Out-Null
Push-Location $proj
try {
    & $csc "@build.rsp"
    if ($LASTEXITCODE -ne 0) { throw "编译失败 EXIT=$LASTEXITCODE" }
} finally { Pop-Location }

# 3) 落盘为带版本号的文件名，清理同族旧 exe
$exe = Join-Path $proj "$baseName.exe"
Copy-Item -LiteralPath (Join-Path $build 'panel.exe') -Destination $exe -Force
Get-ChildItem -LiteralPath $proj -Filter '猫抓调用M3U8批量下载器v*.exe' -File |
    Where-Object { $_.Name -ne "$baseName.exe" } |
    ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force; Write-Host "  已删除旧 exe: $($_.Name)" }

# 4) 打交付 zip
$zip = Join-Path $work "$baseName.zip"
$stage = Join-Path $env:TEMP 'cc_build_stage'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item -LiteralPath $exe -Destination $stage -Force
foreach ($doc in @('使用说明.md', '更新说明.md')) {
    $p = Join-Path $proj $doc
    if (Test-Path $p) { Copy-Item -LiteralPath $p -Destination $stage -Force }
}
if (Test-Path $zip) { Remove-Item $zip -Force }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -CompressionLevel Optimal -Force
Remove-Item $stage -Recurse -Force

# 5) 清理同族旧 zip（含无版本号的旧命名）
Get-ChildItem -LiteralPath $work -Filter '猫抓调用M3U8批量下载器*.zip' -File |
    Where-Object { $_.Name -ne "$baseName.zip" } |
    ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force; Write-Host "  已删除旧 zip: $($_.Name)" }

Write-Host ""
Write-Host "完成:"
Write-Host "  exe: $exe  ($((Get-Item $exe).Length) B)"
Write-Host "  zip: $zip  ($((Get-Item $zip).Length) B)"
