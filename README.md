# 猫抓调用 M3U8 批量下载器

把浏览器扩展「猫抓（Cat-Catch）」嗅探到的 m3u8 链接，一键推送到桌面版 M3U8 批量下载器（逍遥一仙版）的桥接工具。

M3U8 批量下载器(重制版):https://github.com/CC-Hua/M3U8-Batch-downloader

M3U8 批量下载器（逍遥一仙版）:https://www.52pojie.cn/thread-1631141-1-1.html

提供一个 **C# WinForms 控制面板**（单 exe，无运行时依赖），把"部署 / 测试 / 升级 / 卸载"四个操作做成按钮；同时通过自定义协议 `catdl:` 接管猫抓的调用，全程无控制台弹窗。

---

## 功能特性

- **一键部署**：只投放 `catcatch_launcher.exe` + `catcatch.ico`，写入 `downloader.path`，注册 `catdl` 协议，并自检 16 项。
- **一键测试**：检查协议注册、依赖文件、部署目录精简度、模拟一次完整调用链（DryRun，不真下载）。
- **一键升级**：替换部署目录的启动器与图标并自检（升级只动 1 个文件）。
- **一键卸载**：清理协议注册表、AUMID、部署目录与临时文件。
- **部署目录只留调用所需**：就 3 个文件（启动器 / 图标 / downloader.path），四个操作脚本全部内嵌在面板 exe 里，运行时才释放到 `%TEMP%`。
- **真实调用静默化**：猫抓 → `catdl:` → 原生启动器（无中转进程、无窗口）→ HTTP 推送下载器。
- **系统通知**：成功提示是**白底自绘浮窗**（宽度按文字自适应），淡入 200ms → 停留 3 秒 → 淡出 320ms，不抢焦点、点击即收；失败提示仍用 WinRT 通知（留在通知中心可回看），并写部署目录 `catcatch_调用失败.log`。
- **分片忽略失败**：脚本拉起下载器时自动开启下载器的「分片忽略失败」开关，单个分片失败不阻断整个任务。
- **极小体积**：exe 约 131 KB，依赖系统自带 .NET Framework 4.0 + PowerShell 5.1，无需 Python/Qt。

---

## 使用前提

| 项目 | 要求 |
|---|---|
| 系统 | Windows 10 / 11（x64 / x86） |
| 运行时 | 系统自带 .NET Framework 4.0+ 与 PowerShell 5.1 |
| 下载器 | 逍遥一仙 M3U8 批量下载器 v1.4.8 及以上（内置 HTTP 接口 127.0.0.1:8787~8790） |
| 浏览器扩展 | 猫抓（Cat-Catch），用于嗅探 m3u8 链接 |
| 无需 | Python、配置包、安装步骤——解压双击 exe 即可 |

---

## 快速开始

1. 从 [Releases](../../releases) 下载 `猫抓调用M3U8批量下载器vX.Y.Z.zip` 并解压。
2. 双击 `猫抓调用M3U8批量下载器vX.Y.Z.exe`（无需安装）。
3. 点 **一键部署**，选择你的 M3U8 下载器 exe（路径会自动记住）。
4. 点 **一键测试**，看到「16 通过 / 0 失败」即完成。

之后在猫抓里配置「调用程序」即可，参数模板见 [`使用说明.md`](使用说明.md) 第 4 节。

---

## 工作原理

### 调用链

```
猫抓 (浏览器扩展)
  │  catdl:"${url}" "${referer}" "${title}"
  ▼
catcatch_launcher.exe  (catdl 协议的默认处理器：自己解析原始命令行 → 找端口 → HTTP 推送 → 弹通知)
  ▼
M3U8 批量下载器  (127.0.0.1:8787~8790 内置 HTTP 接口)
```

注册表 `HKCU\Software\Classes\catdl\shell\open\command` 的默认值就是 `"…\catcatch_launcher.exe" "%1"`，没有任何中间转发层（早期版本用的 `URLProtocol.exe` 中转已删除，单次点击省约 575ms）。

### 启动器要点（scripts/Launcher.cs）

- **入参还原**：系统按 `"%1"` 字面替换后，argv 会被拆碎；启动器用 `GetCommandLineW()` 取原始命令行自己解析，并兼容猫抓把整条模板做 URL 编码（`%22`/`%20`）单参数传入的形态。
- **推送协议**：默认模式 1（`data=base64(GBK配置内容)`），失败自动降级模式 2（`data=原文&type=2`）；成功判定为 `stat` + `message=success` + `code=0` 三字段。
- **端口探测与缓存**：8787~8790 并发探测（60ms 窗口，连上后留 40ms 让更低端口落定）；命中端口写入部署目录 `port.cache`，下次先用 `/info` 校验缓存端口（必须含 `ver` 字段）再直连，省掉一次探测。等下载器起来时按 40ms 轮询。缓存失效或被别的程序占用只会退回慢路径，不会导致调用失败。
- **HTTP 走裸 socket**：自己发 HTTP/1.0（GET/POST）取代 `HttpWebRequest`——.NET 里第一次 `WebRequest.Create` 自身要 460–620ms（初始化整条 HTTP 栈），本地回环真实请求只要几毫秒；异常/收到残包才回退 `HttpWebRequest`，连不上/超时**不重复等第二次**。连接等待另有 400ms 硬上限：有些机器连"没人监听的本地端口"要 ~2 秒才回 RST（本机实测 2029–2057ms），没有这个上限，校验一次失效的 `port.cache` 就会白等 4–5 秒。
- **分片忽略失败**：新拉起下载器时推送 `#NFAIL,1`（配置命令，不产生任务）；下载器已在运行时不推送，保留用户手动设置。
- **文件名**：取猫抓传入的标题，清洗 `\/:*?"<>|,` 等非法字符，空则回退时间戳。
- **通知**：成功走自绘浮窗（`ToastCard`，无焦点置顶、`WS_EX_NOACTIVATE`，淡入 200ms → 停留 3 秒 → 淡出 320ms，点一下提前收），原因：WinRT 横幅由通知中心托管，只有 `Show()`/`Hide()`，`Hide()` 是硬切、没有淡出 API。失败仍用 WinRT Toast（留在通知中心便于回看）；WinRT 不可用的老系统回退 NotifyIcon 气泡。
- **AUMID**：显式注册 `CatCatch.XiaoyaoYixian.Bridge`（DisplayName=猫抓调用M3U8批量下载器，IconUri=部署目录\catcatch.ico），写注册表前先比对，值没变不落盘。
- **失败日志**：部署目录 `catcatch_调用失败.log`，单文件累积、时间戳分隔、原因自动补全建议；调用日志在 `%TEMP%\catcatch_xyyx.log`（UTF-8，新建时带 BOM）。
- **下载器选择**：优先取 `downloader.path` 所在目录里的 `M3U8.exe`，没有就取该目录**最新的 `M3U8*.exe`**（按修改时间，同一时间再比 FileVersion）；`downloader.path` 只当目录线索与兜底，换新版下载器不用重新部署。`deploy.ps1` / `test.ps1` 用同一套规则。

### 单 exe 自包含 + 部署目录最小化

面板 exe 通过 csc 的 `/resource` 把四个操作脚本、启动器、图标编译进程序集，运行时释放到 `%TEMP%\catcatch_panel\scripts\`。部署目录只保留调用链必需的三个文件：

```
<下载器目录>\catcatch\
  catcatch_launcher.exe   协议默认处理器
  catcatch.ico            Toast 图标（AUMID IconUri）
  downloader.path         下载器路径
  （运行时产物：port.cache、catcatch_调用失败.log）
```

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
2. 若 `scripts\Launcher.cs` 比产物新，先用 csc 重编 `scripts\catcatch_launcher.exe`；
3. 编译面板到 `_build\panel.exe`（`build.rsp` 用绝对路径，可在任意目录构建）；
4. 落盘为 `猫抓调用M3U8批量下载器v<版本>.exe`；
5. 打同版本名的 zip（含 exe + 使用说明 + 更新说明）；
6. 清理同族旧文件。

版本号唯一来源是 `Program.cs` 的 `VERSION` 常量——改它即可，文件名自动跟随。

### 目录说明

| 路径 | 说明 |
|---|---|
| `Program.cs` | 控制面板主程序（C# WinForms） |
| `scripts\Launcher.cs` | 原生启动器源码（编译为 `scripts\catcatch_launcher.exe`，唯一的协议处理器） |
| `build.ps1` / `build.rsp` | 构建脚本与编译器响应文件 |
| `app_icon.ico` / `.png` | 应用图标 |
| `scripts\deploy.ps1` / `test.ps1` / `upgrade.ps1` / `uninstall.ps1` | 面板四个按钮对应的脚本（内嵌进 exe，不落到部署目录） |
| `scripts\catcatch_launcher.exe` | 启动器预编译产物（源码资源，需随仓库一起提交） |
| `scripts\catcatch.ico` | 部署到下载器目录的图标（AUMID IconUri） |

---

## 常见问题

**Q: 提示"缺少 downloader.path"？**
先点「一键部署」。若脚本在源包目录运行，`test.ps1` 会自动从注册表定位到已部署副本。

**Q: 通知显示红叉图标？**
检查注册表 `HKCU:\Software\Classes\AppUserModelId\CatCatch.XiaoyaoYixian.Bridge` 的 `IconUri` 是否指向部署目录的 `catcatch.ico`。本版本已通过显式 AUMID 注册规避。

**Q: `port.cache` 的端口被别的程序占用会失败吗？**
不会。读缓存后先用 `/info` 校验（须含 `ver` 字段），不通过就退回 60ms 并发探测并纠正缓存。只有整个端口段被占满且下载器起不来时才会失败，日志会明确写「下载器已启动但 HTTP 接口不可用」。

**Q: 面板测试日志里中文乱码了？**
调用日志是 UTF-8（新建时带 BOM），读取端统一按 UTF-8 解码；旧版曾用默认 GBK 读取导致乱码，v0.0.11 已修复。

**Q: 下载的视频只有几百 K、标称 1080P 实为 600P？**
下载器合并用 `-c copy`（无损重封装），不会重编码降质。画质由猫抓抓到的 m3u8 源决定——请在网页播放器里先切到最高清晰度，再让猫抓嗅探。

**Q: 面板日志里中文乱码 / 子进程编码问题？**
PowerShell 5.1 的 stdout 是 GBK，面板统一用 `Encoding.GetEncoding(936)` 解码；脚本自身输出与日志读写均显式指定编码，不要依赖默认值。

---

## 许可

GPL-3.0。下载器本体（逍遥一仙 M3U8 批量下载器）为独立软件，本项目仅做调用桥接。

## 致谢

- [Cat-Catch](https://github.com/xifangczy/cat-catch) — 猫抓浏览器扩展
- 逍遥一仙 — M3U8 批量下载器及其 HTTP 调用 SDK
