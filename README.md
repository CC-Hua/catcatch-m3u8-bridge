# 猫抓调用 M3U8 批量下载器

把浏览器扩展「猫抓（Cat-Catch）」嗅探到的 m3u8 链接，一键推送到桌面版 M3U8 批量下载器（逍遥一仙版）的桥接工具。

M3U8 批量下载器(重制版):https://github.com/CC-Hua/M3U8-Batch-downloader

M3U8 批量下载器（逍遥一仙版）:https://www.52pojie.cn/thread-1631141-1-1.html

提供一个 **C# WinForms 控制面板**（单 exe，无运行时依赖），把"部署 / 测试 / 升级 / 卸载"四个操作做成按钮；同时通过自定义协议 `catdl://` 接管猫抓的调用，全程无控制台弹窗。

---

## 功能特性

- **一键部署**：把桥接脚本、启动器、图标复制到下载器目录，写入 `downloader.path`，注册 `catdl` 协议，并自检 11 项。
- **一键测试**：检查协议注册、依赖文件、模拟一次完整调用链（DryRun，不真下载）。
- **一键升级**：把新版脚本同步到已部署副本并刷新注册表。
- **一键卸载**：清理协议注册表、部署脚本与临时文件。
- **真实调用静默化**：猫抓 → `catdl://` → 无窗口启动器 → PowerShell 桥接脚本，不弹黑窗口。
- **托盘气泡通知**：调用成功后弹系统通知（WinRT Toast，精确控制显示 2 秒）；失败时写桌面失败日志。
- **分片忽略失败**：脚本拉起下载器时自动开启下载器的「分片忽略失败」开关，单个分片失败不阻断整个任务。
- **极小体积**：exe 约 150 KB，依赖系统自带 .NET Framework 4.0 + PowerShell 5.1，无需 Python/Qt。

---

## 使用前提

| 项目 | 要求 |
|---|---|
| 系统 | Windows 10 / 11（x64 / x86） |
| 运行时 | 系统自带 .NET Framework 4.0+ 与 PowerShell 5.1 |
| 下载器 | 逍遥一仙 M3U8 批量下载器 v1.4.8 及以上（内置 HTTP 接口 127.0.0.1:8787） |
| 浏览器扩展 | 猫抓（Cat-Catch），用于嗅探 m3u8 链接 |
| 无需 | Python、配置包、安装步骤——解压双击 exe 即可 |

---

## 快速开始

1. 从 [Releases](../../releases) 下载 `猫抓调用M3U8批量下载器vX.Y.Z.zip` 并解压。
2. 双击 `猫抓调用M3U8批量下载器vX.Y.Z.exe`（无需安装）。
3. 点 **一键部署**，选择你的 M3U8 下载器 exe（路径会自动记住）。
4. 点 **一键测试**，看到「11 通过 / 0 失败」即完成。

之后在猫抓里配置「调用程序」即可，参数模板见 [`使用说明.md`](使用说明.md) 第 4 节。

---

## 工作原理

### 调用链

```
猫抓 (浏览器扩展)
  │  catdl:"${url}" "${referer}" "${title}"
  ▼
URLProtocol.exe  (注册 catdl 协议的系统入口)
  ▼
catcatch_launcher.exe  (C# 无窗口启动器，CreateNoWindow 拉起 PowerShell)
  ▼
catcatch_xyyx.ps1  (桥接脚本：生成配置 → 确保下载器运行 → HTTP 推送)
  ▼
M3U8 批量下载器  (127.0.0.1:8787 内置 HTTP 接口)
```

### 桥接脚本要点（scripts/catcatch_xyyx.ps1）

- **推送协议**：默认模式 1（`data=base64(GBK配置内容)`），失败自动降级模式 2（`data=原文&type=2`）；成功判定为 `stat` + `message=success` + `code=0` 三字段。
- **分片忽略失败**：脚本新拉起下载器时推送 `#NFAIL,1`（持续生效配置命令，不产生任务）；下载器已运行时不推送，保留用户手动设置。
- **文件名**：取猫抓传入的标题，清洗 `\/:*?"<>|,` 等非法字符，空则回退时间戳。
- **气泡通知**：使用 WinRT 原生 Toast（`Windows.UI.Notifications`）。Windows 11 会把传统 `NotifyIcon.ShowBalloonTip` 转成系统 Toast 并忽略其 timeout 参数（固定显示约 5 秒），因此改用 WinRT `Show()` + 定时 `Hide()` 精确控制为 2 秒；WinRT 不可用的老系统回退到 NotifyIcon。
- **AUMID**：显式注册 `CatCatch.XiaoyaoYixian.Bridge`（DisplayName=猫抓调用M3U8批量下载器，IconUri=部署目录\catcatch.ico）并调用 `SetCurrentProcessExplicitAppUserModelID`。原因：Toast 标题栏图标取自 AUMID 注册表映射，而非 `BalloonTipIcon`；不显式设置会沿用历史遗留图标（如红叉）。
- **失败日志**：部署目录 `catcatch_调用失败.log`，单文件累积、时间戳分隔、原因自动补全。
- **下载器选择**：`downloader.path` 优先；缺失时扫描 `M3U8*.exe`，按 exe 文件版本（FileVersion）数值最高挑选，而非修改时间。

### 单 exe 自包含

面板 exe 通过 csc 的 `/resource` 把脚本与启动器编译进程序集，运行时释放到 `%TEMP%\catcatch_panel\scripts\`。配置包方案已废弃。

### 控制面板

`Program.cs`（C# 5 语法，单文件）用 `System.Windows.Forms` 手绘扁平化界面：四个圆角按钮 + 实时日志文本框。通过注册表 `HKCU\Software\Classes\catdl\shell\open\command` 定位权威部署目录，避免 exe 旁的副本被旧包覆盖导致版本错乱。

---

## 从源码构建

```powershell
# 需 .NET Framework 4.x 的 csc.exe（系统自带）
.\build.ps1
```

`build.ps1` 会：
1. 从 `Program.cs` 的 `VERSION` 常量读取版本号；
2. 编译到 `_build\panel.exe`（`build.rsp` 全相对路径，可在任意目录构建）；
3. 落盘为 `猫抓调用M3U8批量下载器v<版本>.exe`；
4. 打同版本名的 zip（含 exe + 使用说明 + 更新说明）；
5. 清理同族旧文件。

版本号唯一来源是 `Program.cs` 的 `VERSION` 常量——改它即可，文件名自动跟随。

### 目录说明

| 路径 | 说明 |
|---|---|
| `Program.cs` | 控制面板主程序（C# WinForms） |
| `Launcher.cs` | 无窗口启动器源码（编译为 `scripts\catcatch_launcher.exe`） |
| `build.ps1` / `build.rsp` | 构建脚本与编译器响应文件 |
| `app_icon.ico` / `.png` | 应用图标 |
| `scripts\catcatch_xyyx.ps1` | 核心桥接脚本 |
| `scripts\deploy.ps1` / `test.ps1` / `upgrade.ps1` / `uninstall.ps1` | 面板四个按钮对应的脚本 |
| `scripts\URLProtocol.exe` | catdl 协议注册入口 |
| `scripts\catcatch_launcher.exe` | 无窗口启动器 |
| `scripts\catcatch.ico` | 部署到下载器目录的图标（AUMID IconUri） |

---

## 常见问题

**Q: 提示"缺少 downloader.path"？**
先点「一键部署」。若脚本在源包目录运行，`test.ps1` 会自动从注册表定位到已部署副本。

**Q: 托盘气泡显示红叉？**
检查注册表 `HKCU\Software\Classes\AppUserModelId\CatCatch.XiaoyaoYixian.Bridge` 的 `IconUri` 是否指向部署目录的 `catcatch.ico`。本版本已通过显式 AUMID 注册规避。

**Q: 下载的视频只有几百 K、标称 1080P 实为 600P？**
下载器合并用 `-c copy`（无损重封装），不会重编码降质。画质由猫抓抓到的 m3u8 源决定——请在网页播放器里先切到最高清晰度，再让猫抓嗅探。

**Q: 子进程日志中文乱码？**
PowerShell 5.1 输出管道是 GBK，脚本统一用 `Encoding.GetEncoding(936)` 解码，不要用"先试 UTF-8"。

---

## 许可

GPL-3.0。下载器本体（逍遥一仙 M3U8 批量下载器）为独立软件，本项目仅做调用桥接。

## 致谢

- [Cat-Catch](https://github.com/xifangczy/cat-catch) — 猫抓浏览器扩展
- 逍遥一仙 — M3U8 批量下载器及其 HTTP 调用 SDK
