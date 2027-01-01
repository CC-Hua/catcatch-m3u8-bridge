using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace CatcatchLauncher
{
    // 猫抓(Cat-Catch) -> 逍遥一仙 M3U8批量下载器：原生桥接启动器
    //
    // catdl 协议的唯一处理器：catdl\shell\open\command 默认值 = "catcatch_launcher.exe" "%1"
    // 入参是整条原始协议串，由本程序自己解析：
    //   catdl:"<url>" "<referer>" "<title>" [-DryRun]
    // 真机点击时系统会把它做字面替换后传入，且猫抓还会把整条做 URL 编码(引号=%22、空格=%20)，
    // 两种形态都要还原；旧版的 URLProtocol.exe 中转层已废弃（实测每次点击多花 ~575ms）。
    //
    // 旧版自己只做一件事：用 CreateNoWindow 拉起 PowerShell 执行 catcatch_xyyx.ps1，
    // 每次调用要付出 PowerShell 5.1 启动(~0.9s) + 脚本解析(~0.37s) + 脚本逻辑(~0.35s)。
    // 本版把整条桥接逻辑搬进进程内，不再启动 PowerShell，单次调用约 20~80ms。
    // 脚本路径仍然接收但只用于兼容旧 Target，不再执行。
    static class Program
    {
        const string Aumid = "CatCatch.XiaoyaoYixian.Bridge";
        const string AppTitle = "猫抓调用M3U8批量下载器";
        const int PortFrom = 8787;
        const int PortTo = 8790;
        // 端口探测窗口：本机回环 connect 成功/失败都是毫秒级，60ms 足够。
        // 原来 150ms 纯属空等，冷启动每次判定都要白付这笔时间。
        const int ProbeWindowMs = 60;
        // 等下载器把 HTTP 端口起来时的轮询间隔（原为 200ms，判定粒度过粗）
        const int BootPollMs = 40;
        const int BootDeadlineMs = 20000;
        const int MutexWaitMs = 5000;

        static string DeployDir;
        static string ExeDir;
        static string Downloader;
        static string LogFile;
        static string IconFile;
        static string PortCache;
        static string Content_;

        static readonly StringBuilder LogBuf = new StringBuilder();
        static bool DryRun;
        static bool CatCatchTest;
        static string Url = "", Referer = "", Title = "";

        // 收尾状态：与脚本的 Finish 一一对应
        static int GateCode = 0;
        static string GateWhy = "";
        static bool GateFail = false;
        static bool GateSilent = false;

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        static extern IntPtr GetCommandLineW();

        [DllImport("user32.dll")]
        static extern bool SetProcessDPIAware();

        // exe 路径之后的原始命令行文本（未做 argv 拆分）。
        // 真实点击时系统按 "%1" 做字面替换，argv 会被拆成多段(标题里的空格、结尾多余引号都会走样)，
        // 只有拿到原始文本才能按猫抓模板的引号规则精确还原 url / referer / title。
        static string RawTail()
        {
            try
            {
                string line = Marshal.PtrToStringUni(GetCommandLineW()) ?? "";
                int i = 0;
                if (i < line.Length && line[i] == '"')
                {
                    i++;
                    while (i < line.Length && line[i] != '"') i++;
                    if (i < line.Length) i++;
                }
                else
                {
                    while (i < line.Length && !char.IsWhiteSpace(line[i])) i++;
                }
                return line.Substring(i).Trim();
            }
            catch { return ""; }
        }

        [STAThread]
        static int Main(string[] args)
        {
            int code = 1;
            try
            {
                code = Run(args);
            }
            catch (Exception ex)
            {
                Log("EXCEPTION " + ex.Message);
                GateCode = 1; GateFail = true; GateWhy = "运行异常: " + ex.Message;
            }
            FlushLog();
            return code;
        }

        static int Run(string[] args)
        {
            Log("=== invoke (native) ===");
            ParseArgs(args);
            ResolvePaths();

            Log("Url=" + Url);
            Log("Referer=" + Referer + " (忽略: 不使用自定义协议头)");
            Log("Title=" + Title);

            if (CatCatchTest)
            {
                Log("TEST 目标: " + Downloader);
                Log("TEST 参数: Url=" + Url + " ; Title=" + Title + " (Referer 忽略)");
                return 0;
            }
            // 调试用：只弹一次成功通知（自绘浮窗），不碰下载器
            foreach (string a in args)
            {
                if (string.Equals(a, "-ToastTest", StringComparison.OrdinalIgnoreCase))
                {
                    Log("ToastTest: 仅弹通知，不推送");
                    Finish(0, "", false, false);
                    return 0;
                }
            }
            if (string.IsNullOrWhiteSpace(Url))
            {
                Log("ERROR url empty");
                Finish(1, "链接为空(Url empty)", true, false);
                return 1;
            }
            if (!Regex.IsMatch(Url, "^https?://", RegexOptions.IgnoreCase))
            {
                Log("ERROR bad scheme");
                Finish(2, "链接协议不是 http/https", true, false);
                return 2;
            }
            // 还原结构字符后 url 里可能残留空格，URL 里的空格一律回写成 %20，避免下载器取错链接
            Url = Regex.Replace(Url, "[\r\n\t]", "").Replace(",", "%2C").Replace(" ", "%20");

            if (!File.Exists(Downloader))
            {
                Log("ERROR downloader missing: " + Downloader);
                Finish(1, "下载器不存在: " + Downloader, true, false);
                return 1;
            }

            string fileName = BuildFileName();
            Log("FileName=" + fileName);
            Content_ = fileName + "," + Url;
            Log("content=" + Content_);

            if (DryRun)
            {
                Log("DryRun skip launch");
                return 0;
            }

            using (var mtx = new Mutex(false, @"Local\CatchDlBridge"))
            {
                bool locked = false;
                try { locked = mtx.WaitOne(MutexWaitMs); }
                catch (AbandonedMutexException) { locked = true; }   // 上一次异常退出，直接接管
                if (!locked)
                {
                    Log("busy: skip");
                    return 0;
                }
                try { Gate(); }
                finally { try { mtx.ReleaseMutex(); } catch { } }
            }

            // 锁已释放、退出临界区后再弹气泡，避免持锁期间弹窗
            if (!GateSilent) Finish(GateCode, GateWhy, GateFail, false);
            return GateCode;
        }

        // ---------- 参数 ----------
        static void ParseArgs(string[] args)
        {
            string first = (args.Length > 0 && args[0] != null) ? args[0] : "";
            Log("argc=" + args.Length + (args.Length == 1 ? " arg0[" + args[0] + "]" : ""));

            // 情况1：单参数且已是干净的协议串（test.ps1 / 手工直调）
            if (args.Length == 1 && IsProtocolHead(first))
            {
                Log("entry=raw-protocol(single)");
                ParseRawProtocol(first);
                return;
            }

            // 情况2：真实点击 —— 系统把正文替换进 "%1"，argv 被拆碎，改用原始命令行文本还原
            if (IsProtocolHead(first))
            {
                string tail = RawTail();
                Log("entry=raw-protocol(cmdline)");
                Log("cmdline=" + tail);
                ParseRawProtocol(tail);
                return;
            }

            // 情况3：命令行已切分（手工直调 / 自检脚本），按位置取参数
            Log("entry=argv");
            var pos = new List<string>();
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i] ?? "";
                // 旧 Target 形态首个参数是 .ps1 路径，只用于兼容，不执行
                if (i == 0 && a.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase)) continue;
                if (a.Length > 1 && (a[0] == '-' || a[0] == '/'))
                {
                    ApplySwitch(a);
                    continue;
                }
                pos.Add(a);
            }
            Assign(pos);
        }

        static bool IsProtocolHead(string s)
        {
            if (string.IsNullOrEmpty(s)) return false;
            s = s.TrimStart();
            return s.StartsWith("catdl:", StringComparison.OrdinalIgnoreCase);
        }

        // 原始协议串：catdl:"<url>" "<referer>" "<title>" [-DryRun]
        // 规则与猫抓参数模板一致：双引号内整体作为一个参数，引号外按空白切分；
        // 裸词（-DryRun / -CatCatchTest）按开关处理。url 或 title 里带空格、逗号都能正确还原。
        static void ParseRawProtocol(string raw)
        {
            string s = (raw ?? "").Trim();
            // 真实点击形态：猫抓把整条模板做 URL 编码后作为单个参数传出（引号=%22、空格=%20），
            // 必须自己还原结构字符。只还原结构字符，url 里其余的 %xx 原样保留
            // (稍后把 url 里的空格再编码回 %20)。
            if (s.IndexOf("%22", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                s = Regex.Replace(s, "%22", "\"", RegexOptions.IgnoreCase);
                s = Regex.Replace(s, "%20", " ", RegexOptions.IgnoreCase);
                s = Regex.Replace(s, "%09", " ", RegexOptions.IgnoreCase);
                Log("decoded=percent");
            }
            // 系统按 "%1" 替换时会在这段正文外面再套一层引号，剥掉一层即可
            if (s.StartsWith("\"")) s = s.Substring(1).TrimStart();
            if (s.StartsWith("catdl:", StringComparison.OrdinalIgnoreCase)) s = s.Substring(6);
            s = s.TrimStart('/');       // 容忍 catdl://"<url>" 这种写法

            var pos = new List<string>();
            var quoted = new List<bool>();
            var sb = new StringBuilder();
            int i = 0;
            while (i < s.Length)
            {
                char c = s[i];
                if (c == '"')
                {
                    // 成对引号：整段作为一个参数（不再做转义还原，猫抓模板不产生转义引号）
                    sb.Length = 0;
                    int j = i + 1;
                    bool closed = false;
                    while (j < s.Length)
                    {
                        if (s[j] == '"') { closed = true; break; }
                        sb.Append(s[j]);
                        j++;
                    }
                    pos.Add(sb.ToString());
                    quoted.Add(true);
                    i = closed ? j + 1 : j;
                }
                else if (char.IsWhiteSpace(c))
                {
                    i++;
                }
                else
                {
                    // 裸词：到空白为止
                    sb.Length = 0;
                    int j = i;
                    while (j < s.Length && !char.IsWhiteSpace(s[j])) { sb.Append(s[j]); j++; }
                    // 末尾可能粘着 "%1" 外层引号的收尾，先去掉
                    string tok = sb.ToString().TrimEnd('"');
                    if (ApplySwitch(tok)) { i = j; continue; }
                    if (tok.Length > 0) { pos.Add(tok); quoted.Add(false); }
                    i = j;
                }
            }
            AssignRaw(pos, quoted);
        }

        // 返回 true 表示这是一枚开关（已消费），false 表示是普通参数
        static bool ApplySwitch(string a)
        {
            if (string.IsNullOrEmpty(a)) return false;
            string s = a.Trim().Trim('"');
            if (s.Length < 2 || (s[0] != '-' && s[0] != '/')) return false;
            string sw = s.TrimStart('-', '/').ToLowerInvariant();
            if (sw == "dryrun") { DryRun = true; return true; }
            if (sw == "catcatchtest") { CatCatchTest = true; return true; }
            return false;
        }

        static void Assign(List<string> pos)
        {
            if (pos.Count > 0) Url = pos[0];
            if (pos.Count > 1) Referer = pos[1];
            if (pos.Count > 2) Title = DecodeTitlePercent(pos[2]);
        }

        // Edge 通过自定义协议传参时会把非 ASCII 字符（如中文标题）编码成 UTF-8 百分号形式
        // （%E6%AF%8F…）。协议结构字符 %22/%20/%09 已在解析前还原，这里只还原标题内容；
        // URL 段保持原样，避免误伤地址里本身的 %xx 转义。
        static string DecodeTitlePercent(string title)
        {
            if (string.IsNullOrEmpty(title) || title.IndexOf('%') < 0) return title;
            try { return Uri.UnescapeDataString(title); }
            catch { return title; }
        }

        // 原始协议串模式的赋值：
        // 正常形态下 title 在引号里整体成段；但某些 ShellExecute 路径会把引号剥掉，
        // 导致 title 里的空格被当成参数分隔。此时把第 3 段之后的内容重新拼回 title。
        static void AssignRaw(List<string> pos, List<bool> quoted)
        {
            if (pos.Count > 0) Url = pos[0];
            if (pos.Count > 1) Referer = pos[1];
            if (pos.Count <= 2) return;

            bool titleQuoted = quoted.Count > 2 && quoted[2];
            if (!titleQuoted && pos.Count > 3)
            {
                var sb = new StringBuilder();
                for (int i = 2; i < pos.Count; i++)
                {
                    if (i > 2) sb.Append(' ');
                    sb.Append(pos[i]);
                }
                Title = sb.ToString();
            }
            else
            {
                Title = pos[2];
            }
            Title = DecodeTitlePercent(Title);
        }

        // ---------- 路径 ----------
        static void ResolvePaths()
        {
            // 不用 Application.ExecutablePath：那会提前加载 WinForms，拖慢启动
            string exePath = Assembly.GetEntryAssembly().Location;
            DeployDir = Path.GetDirectoryName(exePath);
            LogFile = Path.Combine(Path.GetTempPath(), "catcatch_xyyx.log");
            IconFile = Path.Combine(DeployDir, "catcatch.ico");
            PortCache = Path.Combine(DeployDir, "port.cache");
            ExeDir = DeployDir;

            string saved = "";
            string cfg = Path.Combine(DeployDir, "downloader.path");
            if (File.Exists(cfg))
            {
                try { saved = File.ReadAllText(cfg, Encoding.UTF8).Trim(); }
                catch { saved = ""; }
            }
            string start = "";
            if (saved.Length > 0)
            {
                try { start = Path.GetDirectoryName(saved); } catch { start = ""; }
            }
            if (string.IsNullOrEmpty(start) || !Directory.Exists(start)) start = DeployDir;

            // 选下载器：先认目录里的 M3U8.exe，没有再取其中最新的 M3U8*.exe；
            // downloader.path 只当"目录线索 + 兜底"，换新版后无需重新部署。
            string usedDir;
            Downloader = PickDownloader(start, out usedDir);
            if (!string.IsNullOrEmpty(Downloader))
            {
                ExeDir = usedDir;
                Log("downloader: " + Downloader);
            }
            else if (saved.Length > 0 && File.Exists(saved))
            {
                Downloader = saved;
                ExeDir = Path.GetDirectoryName(saved);
                Log("downloader: " + Downloader + " (downloader.path)");
            }
            else
            {
                Downloader = Path.Combine(ExeDir, "M3U8.exe");
                Log("downloader: " + Downloader + " (默认名，可能不存在)");
            }
        }

        // 目录里挑下载器：M3U8.exe 优先；否则最新的 M3U8*.exe（修改时间最新，同时间比版本号）
        static string PickDownloader(string startDir, out string usedDir)
        {
            usedDir = startDir;
            string probe = startDir;
            for (int i = 0; i < 4 && !string.IsNullOrEmpty(probe); i++)
            {
                string plain = Path.Combine(probe, "M3U8.exe");
                if (File.Exists(plain))
                {
                    usedDir = probe;
                    Log("pick: M3U8.exe");
                    return plain;
                }
                string best = null;
                DateTime bestTime = DateTime.MinValue;
                long bestKey = -1;
                try
                {
                    foreach (string f in Directory.GetFiles(probe, "M3U8*.exe"))
                    {
                        DateTime t = File.GetLastWriteTime(f);
                        long k = VersionKey(f);
                        if (t > bestTime || (t == bestTime && k > bestKey)) { best = f; bestTime = t; bestKey = k; }
                    }
                }
                catch { }
                if (best != null)
                {
                    usedDir = probe;
                    Log("pick: newest " + Path.GetFileName(best) + " (" + bestTime.ToString("yyyy-MM-dd HH:mm") + ")");
                    return best;
                }
                try { probe = Path.GetDirectoryName(probe); } catch { probe = null; }
            }
            return null;
        }

        static long VersionKey(string path)
        {
            try
            {
                string raw = FileVersionInfo.GetVersionInfo(path).FileVersion;
                if (string.IsNullOrEmpty(raw)) return -1;
                var nums = new List<long>();
                foreach (string part in Regex.Split(raw, @"[.,\s]+"))
                {
                    long n;
                    if (long.TryParse(part, out n)) nums.Add(n); else break;
                }
                if (nums.Count == 0) return -1;
                while (nums.Count < 4) nums.Add(0);
                return nums[0] * 1000000000000L + nums[1] * 1000000000L + nums[2] * 1000000L + nums[3];
            }
            catch { return -1; }
        }

        static string BuildFileName()
        {
            string name = Title ?? "";
            if (!string.IsNullOrWhiteSpace(name))
            {
                // 逗号会破坏"文件名,链接"的分隔，与脚本保持一致一并替换
                name = Regex.Replace(name, "[\\\\/:*?\"<>|,\\r\\n\\t]", "_");
                name = name.Trim().TrimEnd('.', ' ');
            }
            if (string.IsNullOrWhiteSpace(name)) name = "catcatch_" + DateTime.Now.ToString("yyyyMMdd_HHmmss_fff");
            if (name.Length > 120) name = name.Substring(0, 120);
            return name;
        }

        // ---------- 主流程 ----------
        static void Gate()
        {
            int port = FindPort();
            if (port == 0)
            {
                Log("downloader not running, starting it...");
                var boot = Stopwatch.StartNew();
                try
                {
                    Process.Start(new ProcessStartInfo(Downloader) { WorkingDirectory = ExeDir, UseShellExecute = true });
                }
                catch (Exception ex) { Log("start error: " + ex.Message); }

                // 细粒度轮询：每 BootPollMs 判一次，探测窗口已收到 60ms，
                // 单次判定最坏 ~100ms（原为 200ms 睡眠 + 150ms 窗口 ≈ 350ms）。
                while (boot.ElapsedMilliseconds < BootDeadlineMs)
                {
                    Thread.Sleep(BootPollMs);
                    port = FindPort();
                    if (port > 0) break;
                }
                if (port == 0)
                {
                    Log("ERROR downloader started but HTTP port not reachable");
                    GateCode = 1; GateWhy = "下载器已启动但 HTTP 接口不可用"; GateFail = true;
                    return;
                }
                Log("downloader ready on port " + port + " in " + boot.ElapsedMilliseconds + "ms");
                EnableIgnoreFailed(port);
            }
            else
            {
                Log("downloader already running on port " + port);
            }

            var sw = Stopwatch.StartNew();
            string body = Convert.ToBase64String(Encoding.GetEncoding(936).GetBytes(Content_));
            string resp = HttpPost(Base(port), "data=" + Uri.EscapeDataString(body), 8000);
            int mode = 1;

            if (!PushOk(resp))
            {
                Log("mode1 not accepted, fallback to mode2: " + (resp ?? "null"));
                mode = 2;
                resp = HttpPost(Base(port), "data=" + Uri.EscapeDataString(Content_) + "&type=2", 8000);
            }
            sw.Stop();

            if (PushOk(resp))
            {
                Log(string.Format("pushed via HTTP port {0} mode={1} in {2}ms (silent, no window)", port, mode, sw.ElapsedMilliseconds));
                GateCode = 0;
            }
            else
            {
                Log("push both modes failed: " + (resp ?? "null"));
                GateCode = 1; GateWhy = "推送返回异常(两种模式均未确认任务)"; GateFail = true;
            }
        }

        static void EnableIgnoreFailed(int port)
        {
            try
            {
                string resp = HttpPost(Base(port), "data=" + Uri.EscapeDataString("#NFAIL,1") + "&type=2", 5000);
                if (PushOk(resp)) Log("config #NFAIL,1 applied (分片忽略失败已启用)");
                else Log("config #NFAIL not accepted: " + (resp ?? "null"));
            }
            catch (Exception ex) { Log("config #NFAIL error: " + ex.Message); }
        }

        static string Base(int port) { return "http://127.0.0.1:" + port + "/"; }

        // 8787~8790 并发探测，共用 ProbeWindowMs 窗口；连上后留 40ms 让更低端口落定。
        // 常见情形是下载器已在跑：先试上次成功的端口，命中就跳过大窗口探测(省 40~60ms)。
        static int FindPort()
        {
            int cached = ReadCachedPort();
            if (cached > 0)
            {
                if (IsDownloader(cached))
                {
                    Log("port from cache: " + cached);
                    return cached;
                }
                Log("cached port " + cached + " not available");
            }

            var socks = new List<KeyValuePair<int, Socket>>();
            for (int p = PortFrom; p <= PortTo; p++)
            {
                try
                {
                    var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
                    s.BeginConnect(IPAddress.Loopback, p, null, null);
                    socks.Add(new KeyValuePair<int, Socket>(p, s));
                }
                catch { }
            }

            var open = new List<int>();
            var watch = Stopwatch.StartNew();
            long firstAt = -1;
            while (watch.ElapsedMilliseconds < ProbeWindowMs)
            {
                foreach (var kv in socks)
                    if (!open.Contains(kv.Key) && kv.Value.Connected) open.Add(kv.Key);
                if (open.Count > 0)
                {
                    if (firstAt < 0) firstAt = watch.ElapsedMilliseconds;
                    if (watch.ElapsedMilliseconds - firstAt >= 40) break;
                }
                Thread.Sleep(5);
            }
            watch.Stop();
            foreach (var kv in socks) { try { kv.Value.Close(); } catch { } }

            open.Sort();
            foreach (int p in open) if (IsDownloader(p)) { WriteCachedPort(p); return p; }
            return 0;
        }

        static int ReadCachedPort()
        {
            try
            {
                if (PortCache == null || !File.Exists(PortCache)) return 0;
                int p;
                if (int.TryParse(File.ReadAllText(PortCache, Encoding.ASCII).Trim(), out p) && p >= PortFrom && p <= PortTo) return p;
            }
            catch { }
            return 0;
        }

        static void WriteCachedPort(int port)
        {
            try
            {
                if (PortCache == null) return;
                string old = File.Exists(PortCache) ? File.ReadAllText(PortCache, Encoding.ASCII).Trim() : "";
                if (old == port.ToString()) return;      // 值没变就不写盘
                File.WriteAllText(PortCache, port.ToString(), Encoding.ASCII);
            }
            catch { }
        }

        // 光有监听不够，还要确认是下载器(返回 /info 带 ver 字段)
        static bool IsDownloader(int port)
        {
            // 本地下载器 /info 正常是毫秒级；连接上限另有 ConnectWaitMs 兜着，
            // 这里的 800ms 只限制"连上了却迟迟不回话"的情况。
            string body = HttpGet("http://127.0.0.1:" + port + "/info", 800);
            return body != null && Regex.IsMatch(body, "\"ver\"\\s*:");
        }

        // ---------- HTTP ----------
        static HttpWebRequest MakeRequest(string url, string method, int timeout)
        {
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Method = method;
            req.Timeout = timeout;
            req.ReadWriteTimeout = timeout;
            req.Proxy = null;                 // 本地回环绝不能走系统代理
            req.KeepAlive = false;
            req.ServicePoint.Expect100Continue = false;
            return req;
        }

        // ---------- HTTP ----------
        // 优先裸 socket：.NET 的 HttpWebRequest 首次创建就要 460~620ms（WebRequest.Create 内部
        // 初始化整条 HTTP 栈），而本地回环一个请求真实只需几毫秒。这里自己发 HTTP/1.0 请求，
        // 任何异常/非 200 都回退原来的 HttpWebRequest 实现，行为不会比原来差。
        static string HttpGet(string url, int timeout)
        {
            bool retryable;
            string body = HttpRaw(url, "GET", null, timeout, out retryable);
            if (body != null) return body;
            if (!retryable) return null;      // 连不上/不回话：换 HttpClient 也是一样，别白等第二次
            return HttpGetViaWebRequest(url, timeout);
        }

        static string HttpPost(string url, string body, int timeout)
        {
            bool retryable;
            string resp = HttpRaw(url, "POST", body, timeout, out retryable);
            if (resp != null) return resp;
            if (!retryable) return null;
            return HttpPostViaWebRequest(url, body, timeout);
        }

        // 连本地端口最多等这么久。正常下载器 accept 是毫秒级；而有些机器上连"没人监听"的
        // 本地端口要 ~2 秒才回 RST（实测 2029~2057ms），这个上限就是把那种白等切掉。
        const int ConnectWaitMs = 400;

        // 裸 socket 请求；成功返回正文。retryable=true 表示"收到了响应但没解析好"，
        // 值得用 HttpWebRequest 再试一次；连不上/超时/非 200 都不值得重试。
        static string HttpRaw(string url, string method, string form, int timeout, out bool retryable)
        {
            retryable = false;
            try
            {
                Uri u;
                if (!Uri.TryCreate(url, UriKind.Absolute, out u)) return null;
                if (u.Scheme != "http") return null;

                byte[] payload = (form == null) ? new byte[0] : Encoding.UTF8.GetBytes(form);
                var head = new StringBuilder();
                head.Append(method).Append(' ').Append(u.PathAndQuery).Append(" HTTP/1.0\r\n");
                head.Append("Host: ").Append(u.Host).Append(':').Append(u.Port).Append("\r\n");
                head.Append("Connection: close\r\n");
                head.Append("User-Agent: catcatch/1.0\r\n");
                if (form != null)
                {
                    head.Append("Content-Type: application/x-www-form-urlencoded\r\n");
                    head.Append("Content-Length: ").Append(payload.Length).Append("\r\n");
                }
                head.Append("\r\n");

                var ms = new MemoryStream();
                using (var s = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp))
                {
                    IAsyncResult ar = s.BeginConnect(u.Host, u.Port, null, null);
                    int waitMs = timeout < ConnectWaitMs ? timeout : ConnectWaitMs;
                    if (!ar.AsyncWaitHandle.WaitOne(waitMs)) { try { s.Close(); } catch { } return null; }
                    s.EndConnect(ar);
                    s.ReceiveTimeout = timeout;
                    s.SendTimeout = timeout;

                    s.Send(Encoding.ASCII.GetBytes(head.ToString()));
                    if (payload.Length > 0) s.Send(payload);

                    byte[] buf = new byte[4096];
                    int n;
                    while ((n = s.Receive(buf)) > 0) ms.Write(buf, 0, n);
                }

                byte[] all = ms.ToArray();
                if (all.Length == 0) return null;
                int split = -1;
                for (int i = 0; i + 3 < all.Length; i++)
                    if (all[i] == 13 && all[i + 1] == 10 && all[i + 2] == 13 && all[i + 3] == 10) { split = i; break; }
                if (split < 0) { retryable = true; return null; }        // 有响应但不成形，让 HttpWebRequest 再试

                string headers = Encoding.ASCII.GetString(all, 0, split);
                string[] firstLine = headers.Split('\r');
                if (firstLine.Length == 0 || firstLine[0].IndexOf(" 200") < 0) return null;   // 非 200 重试也没用

                int start = split + 4;
                int len = all.Length - start;
                if (Regex.IsMatch(headers, "(?i)transfer-encoding:\\s*chunked"))
                {
                    string de = DecodeChunked(all, start, len);
                    if (de == null) retryable = true;
                    return de;
                }
                return Encoding.UTF8.GetString(all, start, len);
            }
            catch { return null; }
        }

        static string DecodeChunked(byte[] data, int start, int len)
        {
            var outp = new MemoryStream();
            int i = start;
            int end = start + len;
            while (i < end)
            {
                int lineEnd = i;
                while (lineEnd + 1 < end && !(data[lineEnd] == 13 && data[lineEnd + 1] == 10)) lineEnd++;
                string sizeLine = Encoding.ASCII.GetString(data, i, lineEnd - i).Trim();
                int semi = sizeLine.IndexOf(';');
                if (semi >= 0) sizeLine = sizeLine.Substring(0, semi).Trim();
                int size;
                if (!int.TryParse(sizeLine, System.Globalization.NumberStyles.HexNumber, null, out size)) return null;
                i = lineEnd + 2;
                if (size <= 0) break;
                if (i + size > end) size = end - i;
                outp.Write(data, i, size);
                i += size + 2;
            }
            return Encoding.UTF8.GetString(outp.ToArray());
        }

        static string HttpGetViaWebRequest(string url, int timeout)
        {
            try
            {
                using (var resp = (HttpWebResponse)MakeRequest(url, "GET", timeout).GetResponse())
                using (var rs = resp.GetResponseStream())
                using (var sr = new StreamReader(rs, Encoding.UTF8))
                    return sr.ReadToEnd();
            }
            catch { return null; }
        }

        static string HttpPostViaWebRequest(string url, string body, int timeout)
        {
            try
            {
                var req = MakeRequest(url, "POST", timeout);
                req.ContentType = "application/x-www-form-urlencoded";
                byte[] data = Encoding.UTF8.GetBytes(body);
                req.ContentLength = data.Length;
                using (var s = req.GetRequestStream()) s.Write(data, 0, data.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var rs = resp.GetResponseStream())
                using (var sr = new StreamReader(rs, Encoding.UTF8))
                    return sr.ReadToEnd();
            }
            catch (Exception ex) { Log("http error(fallback): " + ex.Message); return null; }
        }

        // stat=true 且 message=success 且 code=0(或老版本无 code 字段)
        static bool PushOk(string json)
        {
            if (json == null) return false;
            bool statOk = Regex.IsMatch(json, "\"stat\"\\s*:\\s*(\"?(true|1)\"?)", RegexOptions.IgnoreCase);
            bool msgOk = Regex.IsMatch(json, "\"message\"\\s*:\\s*\"success\"", RegexOptions.IgnoreCase);
            bool hasCode = Regex.IsMatch(json, "\"code\"\\s*:");
            bool codeOk = !hasCode || Regex.IsMatch(json, "\"code\"\\s*:\\s*\"?0\"?");
            return statOk && msgOk && codeOk;
        }

        // ---------- 收尾：失败日志 + 通知 ----------
        static void Finish(int code, string why, bool fail, bool silent)
        {
            if (silent) return;
            string title = fail ? (AppTitle + " - 调用失败") : AppTitle;
            string text = fail ? ExpandReason(why) : "调用成功，任务已推送到下载器";
            if (fail) WriteCallFailLog(why);
            // 成功：自绘浮窗，可做淡入/淡出；失败：WinRT Toast，留在通知中心便于回看
            if (fail)
            {
                if (!Toast(title, text, true)) Balloon(true, text);
            }
            else if (!FloatToast(title, text))
            {
                if (!Toast(title, text, false)) Balloon(false, text);
            }
        }

        // ---------- 成功提示：自绘浮窗（淡入 → 停留 → 淡出）----------
        // WinRT 的横幅由通知中心托管，应用只有 Show/Hide，Hide 是立即移除、没有淡出，
        // 想要渐变只能自己画：无边框置顶、不抢焦点、右下角淡入、停留 3 秒、再淡出。
        const int HoldMs = 3000;
        const int FadeInMs = 200;
        const int FadeOutMs = 320;

        static bool FloatToast(string title, string text)
        {
            bool ok = false;
            Thread th = new Thread(delegate ()
            {
                try
                {
                    using (ToastCard card = new ToastCard(title, text, IconFile))
                    {
                        ok = card.Play();
                    }
                }
                catch (Exception ex) { Log("float toast error: " + ex.Message); ok = false; }
            });
            th.IsBackground = true;
            try { th.SetApartmentState(ApartmentState.STA); } catch { }
            th.Start();
            th.Join();      // 阻塞到动画结束，保证进程不等动画播完就退出
            return ok;
        }

        // 无焦点、无边框、右下角的小卡片。不激活窗口，所以不会打断你在浏览器里的操作。
        sealed class ToastCard : Form
        {
            readonly float scale;
            volatile bool dismiss;
            readonly Font fTitle;
            readonly Font fBody;
            readonly Color cardBg = Color.White;
            readonly Color cardBorder = Color.FromArgb(214, 214, 214);

            protected override bool ShowWithoutActivation { get { return true; } }

            protected override CreateParams CreateParams
            {
                get
                {
                    CreateParams cp = base.CreateParams;
                    cp.ExStyle |= 0x08000000;   // WS_EX_NOACTIVATE：不抢焦点
                    cp.ExStyle |= 0x00000080;   // WS_EX_TOOLWINDOW：不进 Alt+Tab
                    return cp;
                }
            }

            int S(int v) { return (int)Math.Round(v * scale); }

            public ToastCard(string title, string body, string iconPath)
            {
                try { SetProcessDPIAware(); } catch { }
                using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) scale = Math.Max(1f, g.DpiX / 96f);

                int pad = S(14), iconSz = S(26), gap = S(10);
                fTitle = new Font("Microsoft YaHei UI", 10.5f, FontStyle.Bold, GraphicsUnit.Point);
                fBody = new Font("Microsoft YaHei UI", 9f, FontStyle.Regular, GraphicsUnit.Point);

                string t = title ?? "";
                string b = body ?? "";

                // 宽度自适应：先按单行量出标题与正文所需宽度，取较大者；超过上限才换行
                TextFormatFlags oneLine = TextFormatFlags.NoPadding | TextFormatFlags.SingleLine;
                int titleW = TextRenderer.MeasureText(t, fTitle, new Size(int.MaxValue, S(60)), oneLine).Width;
                int bodyW = TextRenderer.MeasureText(b, fBody, new Size(int.MaxValue, S(60)), oneLine).Width;
                int contentW = Math.Max(titleW, bodyW) + S(2);
                int chromeW = pad + iconSz + gap + pad;          // 图标与左右内边距
                int maxW = S(430);
                int width = Math.Min(chromeW + contentW, maxW);
                if (width < S(180)) width = S(180);              // 防止极短文本卡片过窄

                int textW = width - chromeW;
                int titleH = S(20);
                Size bs = TextRenderer.MeasureText(b, fBody, new Size(textW, S(400)),
                    TextFormatFlags.WordBreak | TextFormatFlags.NoPadding);
                int bodyH = Math.Max(S(18), bs.Height);
                int height = pad + titleH + S(5) + bodyH + pad;

                SuspendLayout();
                FormBorderStyle = FormBorderStyle.None;
                StartPosition = FormStartPosition.Manual;
                ShowInTaskbar = false;
                TopMost = true;
                AutoScaleMode = AutoScaleMode.None;
                BackColor = cardBg;
                DoubleBuffered = true;
                Size = new Size(width, height);
                Text = AppTitle;

                int x = pad;
                if (!string.IsNullOrEmpty(iconPath) && File.Exists(iconPath))
                {
                    PictureBox pic = new PictureBox();
                    pic.Size = new Size(iconSz, iconSz);
                    pic.Location = new Point(pad, pad + S(2));
                    pic.SizeMode = PictureBoxSizeMode.StretchImage;
                    Image ico = LoadIcoBest(iconPath, iconSz);
                    if (ico != null) pic.Image = ico;
                    pic.BackColor = Color.Transparent;
                    pic.MouseClick += delegate { dismiss = true; };
                    Controls.Add(pic);
                    x = pad + iconSz + gap;
                }

                Label lblTitle = new Label();
                lblTitle.Text = t;
                lblTitle.Font = fTitle;
                lblTitle.ForeColor = Color.FromArgb(28, 28, 28);
                lblTitle.BackColor = Color.Transparent;
                lblTitle.AutoSize = false;
                lblTitle.AutoEllipsis = true;
                lblTitle.UseCompatibleTextRendering = false;
                lblTitle.Bounds = new Rectangle(x, pad, width - x - pad, titleH);
                lblTitle.MouseClick += delegate { dismiss = true; };
                Controls.Add(lblTitle);

                Label lblBody = new Label();
                lblBody.Text = b;
                lblBody.Font = fBody;
                lblBody.ForeColor = Color.FromArgb(96, 96, 96);
                lblBody.BackColor = Color.Transparent;
                lblBody.AutoSize = false;
                lblBody.UseCompatibleTextRendering = false;
                lblBody.Bounds = new Rectangle(x, pad + titleH + S(5), width - x - pad, bodyH);
                lblBody.MouseClick += delegate { dismiss = true; };
                Controls.Add(lblBody);

                MouseClick += delegate { dismiss = true; };
                ResumeLayout(false);
            }

            protected override void OnPaint(PaintEventArgs e)
            {
                base.OnPaint(e);
                // 圆角裁切 + 细边框
                int r = S(10);
                using (GraphicsPath path = RoundRect(ClientRectangle, r))
                {
                    Region = new Region(path);
                    using (Pen pen = new Pen(cardBorder))
                    {
                        Rectangle rc = ClientRectangle;
                        rc.Width -= 1; rc.Height -= 1;
                        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
                        using (GraphicsPath bp = RoundRect(rc, r)) e.Graphics.DrawPath(pen, bp);
                    }
                }
            }

            // .NET 的 Icon.ToBitmap() 对"PNG 压缩帧"的 ico 会画成噪点（本项目图标正是这种），
            // 所以自己按 ICONDIR 找最接近目标尺寸的帧，再从偏移处直接解码 PNG。
            static Image LoadIcoBest(string path, int target)
            {
                try
                {
                    byte[] all = File.ReadAllBytes(path);
                    if (all.Length < 6 || all[0] != 0 || all[1] != 0 || all[2] != 1) return null;
                    int count = BitConverter.ToUInt16(all, 4);
                    int bestOff = -1, bestLen = 0, bestDiff = int.MaxValue;
                    for (int i = 0; i < count; i++)
                    {
                        int o = 6 + i * 16;
                        if (o + 16 > all.Length) break;
                        int w = all[o] == 0 ? 256 : all[o];
                        int size = (int)BitConverter.ToUInt32(all, o + 8);
                        int off = (int)BitConverter.ToUInt32(all, o + 12);
                        if (size <= 0 || off <= 0 || off + size > all.Length) continue;
                        if (all[off] != 0x89 || all[off + 1] != 0x50) continue;   // 只要 PNG 帧
                        int diff = Math.Abs(w - target);
                        if (diff < bestDiff) { bestDiff = diff; bestOff = off; bestLen = size; }
                    }
                    if (bestOff < 0) return null;
                    using (MemoryStream ms = new MemoryStream(all, bestOff, bestLen))
                    using (Image raw = Image.FromStream(ms))
                        return new Bitmap(raw);
                }
                catch { return null; }
            }

            static GraphicsPath RoundRect(Rectangle rc, int r)            {
                GraphicsPath p = new GraphicsPath();
                int d = r * 2;
                p.AddArc(rc.X, rc.Y, d, d, 180, 90);
                p.AddArc(rc.Right - d, rc.Y, d, d, 270, 90);
                p.AddArc(rc.Right - d, rc.Bottom - d, d, d, 0, 90);
                p.AddArc(rc.X, rc.Bottom - d, d, d, 90, 90);
                p.CloseFigure();
                return p;
            }

            void Animate(double from, double to, int ms)
            {
                const int step = 15;
                int n = Math.Max(1, ms / step);
                for (int i = 1; i <= n; i++)
                {
                    if (IsDisposed) return;
                    try { Opacity = from + (to - from) * i / n; } catch { return; }
                    try { Application.DoEvents(); } catch { }
                    Thread.Sleep(step);
                }
            }

            public bool Play()
            {
                Opacity = 0;
                Show();
                try
                {
                    Screen scr = Screen.FromPoint(Cursor.Position);
                    Rectangle wa = scr.WorkingArea;
                    Location = new Point(wa.Right - Width - S(16), wa.Bottom - Height - S(16));
                }
                catch { }

                Animate(0.0, 1.0, FadeInMs);

                Stopwatch sw = Stopwatch.StartNew();
                while (!dismiss && sw.ElapsedMilliseconds < HoldMs)
                {
                    Application.DoEvents();
                    Thread.Sleep(15);
                }

                Animate(1.0, 0.0, FadeOutMs);
                Log(string.Format("float toast shown, held {0}ms (fade {1}/{2}ms)", sw.ElapsedMilliseconds, FadeInMs, FadeOutMs));
                return true;
            }
        }

        // WinRT 原生 Toast + 主动 Hide：
        // NotifyIcon 的 ShowBalloonTip 时长参数在 Win10/11 会被系统忽略(固定约5秒)，
        // 只有 WinRT 的 Hide() 能把停留时间压到我们要的 ToastMs。
        // .NET Framework 没有内建 WinRT 投影，这里走 Type.GetType + 反射调用。
        const int ToastMs = 3000;

        static bool Toast(string title, string text, bool error)
        {
            object toast = null;
            object notifier = null;
            try
            {
                Type tm = Type.GetType("Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime");
                Type tn = Type.GetType("Windows.UI.Notifications.ToastNotification, Windows.UI.Notifications, ContentType=WindowsRuntime");
                Type xd = Type.GetType("Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType=WindowsRuntime");
                if (tm == null || tn == null || xd == null) { Log("toast: winrt 不可用，回退气泡"); return false; }

                EnsureAppIdentity();

                string body = text ?? "";
                if (body.Length > 240) body = body.Substring(0, 240) + "…";
                string xml = "<toast duration=\"short\"><visual><binding template=\"ToastText02\">"
                           + "<text id=\"1\">" + XmlEsc(title) + "</text>"
                           + "<text id=\"2\">" + XmlEsc(body) + "</text>"
                           + "</binding></visual></toast>";

                object doc = Activator.CreateInstance(xd);
                if (!Call(doc, "LoadXml", xml)) { Log("toast: LoadXml 不可用，回退气泡"); return false; }

                toast = Activator.CreateInstance(tn, new object[] { doc });
                notifier = InvokeStatic(tm, "CreateToastNotifier", Aumid);
                if (toast == null || notifier == null) { Log("toast: 创建失败，回退气泡"); return false; }

                if (!Call(notifier, "Show", toast)) { Log("toast: Show 不可用，回退气泡"); return false; }

                Stopwatch sw = Stopwatch.StartNew();
                Thread.Sleep(ToastMs);
                Call(notifier, "Hide", toast);   // Hide 失败不致命，交给系统自然超时
                Log(string.Format("toast shown via WinRT, kept {0}ms then hidden", sw.ElapsedMilliseconds));
                return true;
            }
            catch (Exception ex)
            {
                Log("toast error: " + ex.Message);
                return false;
            }
        }

        static string XmlEsc(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Replace("&", "&amp;").Replace("<", "&lt;").Replace(">", "&gt;")
                    .Replace("\"", "&quot;").Replace("'", "&apos;");
        }

        // WinRT 投影类型的 Type 身份可能和反射拿到的不是同一个实例，
        // 所以按"方法名 + 参数个数"定位，避免按参数类型匹配失败。
        static MethodInfo FindMethod(object obj, string name, int argc)
        {
            if (obj == null) return null;
            foreach (MethodInfo m in obj.GetType().GetMethods())
                if (m.Name == name && m.GetParameters().Length == argc) return m;
            return null;
        }

        static bool Call(object obj, string name, params object[] args)
        {
            MethodInfo m = FindMethod(obj, name, args.Length);
            if (m == null) return false;
            m.Invoke(obj, args);
            return true;
        }

        static object InvokeStatic(Type t, string name, params object[] args)
        {
            if (t == null) return null;
            foreach (MethodInfo m in t.GetMethods())
                if (m.Name == name && m.GetParameters().Length == args.Length) return m.Invoke(null, args);
            return null;
        }

        static string ExpandReason(string why)
        {
            if (why == null) return "";
            if (why.Contains("链接为空")) return "猫抓传来的链接参数为空，可能是扩展参数模板配置不正确。\r\n      建议: 检查猫抓\"调用程序\"参数模板是否为 catdl:\"${url}\" 开头的完整模板，并重新保存。";
            if (why.Contains("链接协议")) return "猫抓传来的链接不是 http/https 开头（如 ftp://、blob: 等），下载器不支持。\r\n      建议: 在猫抓中只对 http/https 资源启用\"调用程序\"，或确认页面链接类型后重试。";
            if (why.Contains("下载器不存在")) return "配置记录的 M3U8 下载器 exe 路径已失效（文件被移动、重命名或删除）。\r\n      建议: 到面板点\"一键部署\"，重新选择下载器 exe；或把下载器放回原位置。";
            if (why.Contains("HTTP 接口不可用")) return "下载器 exe 已启动，但其 HTTP 接口(端口8787~8790)长时间未就绪，可能被安全软件拦截或端口被占满。\r\n      建议: 检查安全软件是否拦截了 M3U8 下载器；重启下载器后再试。";
            if (why.Contains("推送返回异常")) return "任务已发到下载器 HTTP 接口，但下载器未返回成功确认，可能是任务格式不被当前版本支持。\r\n      建议: 确认下载器为 v1.4.8 及以上版本；查看 %TEMP%\\catcatch_xyyx.log 中 push 的具体返回。";
            return why;
        }

        static void WriteCallFailLog(string reason)
        {
            try
            {
                string dir = DeployDir;
                if (!Directory.Exists(dir)) dir = Environment.GetFolderPath(Environment.SpecialFolder.Desktop);
                string f = Path.Combine(dir, "catcatch_调用失败.log");
                bool isNew = !File.Exists(f);

                var sb = new StringBuilder();
                if (isNew) sb.AppendLine("猫抓调用逍遥一仙 - 调用失败日志 (累积)").AppendLine();
                sb.AppendLine("==================== " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " ====================");
                sb.AppendLine("机器    : " + Environment.MachineName);
                sb.AppendLine("Url     : " + Url);
                sb.AppendLine("Title   : " + Title);
                sb.AppendLine("下载器  : " + Downloader);
                sb.AppendLine("失败原因: " + ExpandReason(reason));
                File.AppendAllText(f, sb.ToString(), new UTF8Encoding(false));
                Log("失败日志: " + f);
            }
            catch (Exception ex) { Log("fail log error: " + ex.Message); }
        }

        // AUMID：让系统 Toast 显示应用名与图标，而不是 PowerShell 的历史图标
        // 只在注册值与目标不一致时才写注册表（每次点击都写盘没必要）
        static void EnsureAppIdentity()
        {
            const string keyPath = @"Software\Classes\AppUserModelId\" + Aumid;
            try
            {
                bool hasIcon = File.Exists(IconFile);
                bool needWrite = true;
                using (RegistryKey ro = Registry.CurrentUser.OpenSubKey(keyPath))
                {
                    if (ro != null)
                    {
                        needWrite = !(Equals(ro.GetValue("DisplayName"), AppTitle)
                                   && (!hasIcon || Equals(ro.GetValue("IconUri"), IconFile)));
                    }
                }
                if (needWrite)
                {
                    using (RegistryKey k = Registry.CurrentUser.CreateSubKey(keyPath))
                    {
                        if (k != null)
                        {
                            k.SetValue("DisplayName", AppTitle, RegistryValueKind.String);
                            if (hasIcon) k.SetValue("IconUri", IconFile, RegistryValueKind.String);
                        }
                    }
                }
            }
            catch { }
            try { SetCurrentProcessExplicitAppUserModelID(Aumid); } catch { }
        }

        static void Balloon(bool error, string text)
        {
            try
            {
                EnsureAppIdentity();
                var ni = new NotifyIcon();
                try
                {
                    string exe = Assembly.GetEntryAssembly().Location;
                    ni.Icon = Icon.ExtractAssociatedIcon(exe) ?? SystemIcons.Information;
                }
                catch { ni.Icon = error ? SystemIcons.Error : SystemIcons.Information; }

                ni.BalloonTipIcon = error ? ToolTipIcon.Error : ToolTipIcon.Info;
                ni.BalloonTipTitle = error ? (AppTitle + " - 调用失败") : AppTitle;
                ni.BalloonTipText = text;
                ni.Visible = true;
                ni.ShowBalloonTip(4000);
                Application.DoEvents();
                Thread.Sleep(2000);
                ni.Visible = false;
                ni.Dispose();
            }
            catch { }
        }

        // ---------- 日志（内存缓冲，收尾一次落盘） ----------
        static void Log(string msg)
        {
            LogBuf.Append('[').Append(DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss")).Append("] ").Append(msg).Append("\r\n");
        }

        static void FlushLog()
        {
            if (LogBuf.Length == 0) return;
            try
            {
                if (File.Exists(LogFile) && new FileInfo(LogFile).Length > 1024 * 1024)
                {
                    try { File.Delete(LogFile + ".1"); } catch { }
                    try { File.Move(LogFile, LogFile + ".1"); } catch { }
                }
                // 新建时带 UTF-8 BOM，让 Get-Content(-Encoding 缺省)/记事本都能正确识别中文；
                // 追加时 StreamWriter 不会重复写 BOM。
                File.AppendAllText(LogFile, LogBuf.ToString(), new UTF8Encoding(true));
            }
            catch { }
            LogBuf.Length = 0;
        }
    }
}
