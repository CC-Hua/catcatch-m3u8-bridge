using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Management;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace CatcatchPanel
{
    static class Program
    {
        // 声明 DPI 感知：避免 Windows 缩放把自绘文字放大导致重叠/模糊
        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [STAThread]
        static void Main()
        {
            try { SetProcessDPIAware(); } catch { }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }

    // 扁平化卡片按钮：自绘圆角 + 左侧色块图标 + 标题/副标题
    class TileButton : Button
    {
        public Color Accent = Color.FromArgb(47, 111, 237);
        public string Glyph = "";
        public string SubTitle = "";
        private bool hover = false;

        public TileButton(string glyph, string title, string sub, Color accent)
        {
            this.Glyph = glyph;
            this.Text = title;
            this.SubTitle = sub;
            this.Accent = accent;
            this.FlatStyle = FlatStyle.Flat;
            this.FlatAppearance.BorderSize = 0;
            this.BackColor = Color.White;
            this.Cursor = Cursors.Hand;
            this.Height = 84;
            this.MouseEnter += (s, e) => { hover = true; this.Invalidate(); };
            this.MouseLeave += (s, e) => { hover = false; this.Invalidate(); };
        }

        protected override void OnPaint(PaintEventArgs pe)
        {
            Graphics g = pe.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Rectangle r = new Rectangle(0, 0, this.Width - 1, this.Height - 1);
            using (GraphicsPath path = RoundRect(r, 14))
            {
                g.Clear(hover ? Color.FromArgb(251, 252, 255) : Color.White);
                using (SolidBrush b = new SolidBrush(hover ? Color.FromArgb(200, 214, 245) : Color.FromArgb(230, 234, 242)))
                    g.DrawPath(new Pen(b, 1), path);
            }
            // 左侧色块
            using (GraphicsPath box = RoundRect(new Rectangle(18, 18, 48, 48), 12))
            using (SolidBrush bb = new SolidBrush(Accent))
                g.FillPath(bb, box);
            using (Font gf = new Font("Microsoft YaHei", 22, FontStyle.Bold))
            using (SolidBrush wb = new SolidBrush(Color.White))
            {
                StringFormat sf = new StringFormat();
                sf.Alignment = StringAlignment.Center;
                sf.LineAlignment = StringAlignment.Center;
                g.DrawString(Glyph, gf, wb, new RectangleF(18, 18, 48, 48), sf);
            }
            // 标题 + 副标题：按字体实测高度整体垂直居中，避免 DPI 下重叠
            using (Font tf = new Font("Microsoft YaHei", 13, FontStyle.Bold))
            using (Font sf2 = new Font("Microsoft YaHei", 9))
            using (SolidBrush dark = new SolidBrush(Color.FromArgb(31, 39, 51)))
            using (SolidBrush gray = new SolidBrush(Color.FromArgb(138, 148, 166)))
            {
                float titleH = g.MeasureString(this.Text, tf).Height;
                float subH = g.MeasureString(SubTitle, sf2).Height;
                float gap = 3f;
                float totalH = titleH + gap + subH;
                float y = (this.Height - totalH) / 2f;
                float textX = 80f;
                float textW = this.Width - 80f - 16f;
                StringFormat sf = new StringFormat();
                sf.Trimming = StringTrimming.EllipsisCharacter;
                sf.FormatFlags = StringFormatFlags.NoWrap;
                g.DrawString(this.Text, tf, dark, new RectangleF(textX, y, textW, titleH), sf);
                g.DrawString(SubTitle, sf2, gray, new RectangleF(textX, y + titleH + gap, textW, subH), sf);
            }
        }

        static GraphicsPath RoundRect(Rectangle r, int radius)
        {
            GraphicsPath p = new GraphicsPath();
            int d = radius * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    class OpDef
    {
        public string Script;
        public string Name;
        public string Glyph;
        public string Sub;
        public Color Accent;
        public OpDef(string script, string name, string glyph, string sub, Color accent)
        { Script = script; Name = name; Glyph = glyph; Sub = sub; Accent = accent; }
    }

    class MainForm : Form
    {
        // 版本号：每次修改应用后递增（0.0.1 -> 0.0.2 -> 0.0.3 ...）
        private const string VERSION = "0.0.14";

        private TextBox logBox;
        private Label statusLabel;
        private readonly List<TileButton> buttons = new List<TileButton>();
        private bool busy = false;
        private static readonly OpDef[] OPS = new OpDef[] {
            new OpDef("deploy.ps1", "一键部署", "↓", "复制脚本并注册协议", Color.FromArgb(47,111,237)),
            new OpDef("test.ps1",   "一键测试", "✓", "检查协议与调用链",   Color.FromArgb(15,157,88)),
            new OpDef("upgrade.ps1","一键升级", "↑", "同步新版并自检",     Color.FromArgb(240,147,0)),
            new OpDef("uninstall.ps1","一键卸载","✕", "清理协议与脚本",    Color.FromArgb(229,72,77)),
        };

        public MainForm()
        {
            this.Text = "猫抓调用M3U8批量下载器by逍遥一仙版";
            this.MinimumSize = new Size(560, 660);
            this.Size = new Size(580, 680);
            this.StartPosition = FormStartPosition.CenterScreen;
            this.BackColor = Color.FromArgb(244, 246, 251);
            // 窗口图标直接用 exe 内嵌的图标（编译时 /win32icon 已写入），不读外部 ico 文件。
            // 这样极简包只有一个 exe 时，标题栏仍显示猫抓图标而非系统默认图标。
            try
            {
                this.Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            }
            catch { }

            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.Padding = new Padding(24, 22, 24, 20);
            root.RowCount = 6;
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 1));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 190));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));   // 状态栏（文字+关于按钮）
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));   // 日志区
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 18));   // 版本号行
            this.Controls.Add(root);

            // 顶部品牌：标题贴左上角
            Panel head = new Panel { Dock = DockStyle.Fill, Height = 58 };
            Label title = new Label { Text = "猫抓调用M3U8批量下载器by逍遥一仙版", Font = new Font("Microsoft YaHei", 13, FontStyle.Bold), ForeColor = Color.FromArgb(31,39,51), Location = new Point(8, 6), AutoSize = true };
            Label sub = new Label { Text = "扁平化控制面板 · 一键完成部署 / 测试 / 升级 / 卸载", Font = new Font("Microsoft YaHei", 9), ForeColor = Color.FromArgb(122,134,153), Location = new Point(8, 32), AutoSize = true };
            head.Controls.Add(title); head.Controls.Add(sub);
            root.Controls.Add(head, 0, 0);

            Label line = new Label { Dock = DockStyle.Fill, Height = 1, BackColor = Color.FromArgb(230,234,242) };
            root.Controls.Add(line, 0, 1);

            // 2x2 卡片
            TableLayoutPanel grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2 };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grid.Padding = new Padding(0, 8, 0, 8);
            for (int i = 0; i < OPS.Length; i++)
            {
                OpDef op = OPS[i];
                TileButton b = new TileButton(op.Glyph, op.Name, op.Sub, op.Accent);
                b.Dock = DockStyle.Fill;
                b.Margin = new Padding(6);
                b.Tag = op;
                b.Click += Btn_Click;
                buttons.Add(b);
                grid.Controls.Add(b, i % 2, i / 2);
            }
            root.Controls.Add(grid, 0, 2);

            // 状态栏：2 列——左状态文字、右"关于"按钮，互不遮挡
            TableLayoutPanel statusBar = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1, Margin = new Padding(0) };
            statusBar.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            statusBar.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 60));
            statusBar.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            statusLabel = new Label { Dock = DockStyle.Fill, Text = "状态：就绪，请点击上方操作", Font = new Font("Microsoft YaHei", 10), ForeColor = Color.FromArgb(91,102,122), TextAlign = ContentAlignment.MiddleLeft };
            Button aboutBtn = new Button { Text = "关于", Dock = DockStyle.Fill, FlatStyle = FlatStyle.Flat,
                BackColor = Color.White, ForeColor = Color.FromArgb(91,102,122), Font = new Font("Microsoft YaHei", 9), Cursor = Cursors.Hand, Margin = new Padding(0, 3, 0, 3) };
            aboutBtn.FlatAppearance.BorderColor = Color.FromArgb(214, 220, 232);
            aboutBtn.Click += (s, e) => ShowAbout();
            statusBar.Controls.Add(statusLabel, 0, 0);
            statusBar.Controls.Add(aboutBtn, 1, 0);
            root.Controls.Add(statusBar, 0, 3);

            logBox = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical,
                BackColor = Color.FromArgb(30,36,48), ForeColor = Color.FromArgb(215,224,240),
                Font = new Font("Consolas", 10), BorderStyle = BorderStyle.None, Padding = new Padding(10) };
            root.Controls.Add(logBox, 0, 4);

            Log("提示：操作通过 PowerShell 执行，过程与结果实时显示在此。");
            Log("脚本以注册表指向的已部署副本为准，源包目录打开也可正常使用。");

            // 版本号：独立第 6 行，右下角，不遮挡日志与滚动条
            Label versionLabel = new Label {
                Text = "v" + VERSION,
                Font = new Font("Microsoft YaHei", 8),
                ForeColor = Color.FromArgb(150, 160, 178),
                Dock = DockStyle.Fill,
                TextAlign = ContentAlignment.MiddleRight,
                Padding = new Padding(0, 0, 4, 0)
            };
            root.Controls.Add(versionLabel, 0, 5);
        }

        private void ShowAbout()
        {
            string info =
                "猫抓调用M3U8批量下载器 by 逍遥一仙版 · 控制面板\r\n" +
                "版本 v" + VERSION + "\r\n" +
                "========================================\r\n\r\n" +
                "【操作说明】\r\n" +
                "1. 首次使用点「一键部署」，选择逍遥一仙的 M3U8*.exe。\r\n" +
                "2. 点「一键测试」确认全部通过，再配置猫抓扩展参数。\r\n" +
                "3. 猫抓参数模板：\r\n" +
                "   catdl:\"${url}\" \"${referer}\" \"${clipboard|exists:'*','${title}'|replaceAll:'\\\\','_'|replaceAll:'/','_'|filter:'_'}\"\r\n" +
                "4. 升级时用「一键升级」，卸载时用「一键卸载」。\r\n\r\n" +
                "【功能介绍】\r\n" +
                "· 一键部署：投放启动器 + 图标、写 downloader.path、注册 catdl 协议、自检。\r\n" +
                "· 一键测试：检查协议/依赖/调用链，DryRun 不真下载。\r\n" +
                "· 一键升级：替换部署目录的启动器并自检（升级只动 1 个文件）。\r\n" +
                "· 一键卸载：清理协议注册表、AUMID、部署目录、临时文件。\r\n" +
                "· 猫抓真实调用经 catdl 协议直达原生启动器（无中转、无窗口），结果用系统通知提示 3 秒。\r\n\r\n" +
                "【注意事项】\r\n" +
                "· 本程序单一 exe 自包含全部脚本，解压后双击即可，无需安装、无需配置包。\r\n" +
                "· 部署目录（默认 E:\\Program Files\\M3U8\\catcatch）只放调用所需文件：catcatch_launcher.exe、catcatch.ico、downloader.path，由程序自动维护。\r\n" +
                "· 四个操作脚本都在本 exe 内，运行时才会释放到 %TEMP%，部署目录不再铺脚本。\r\n" +
                "· 失败日志为部署目录 catcatch_调用失败.log（累积追加）；调用日志在 %TEMP%\\catcatch_xyyx.log。\r\n" +
                "· 操作通过 PowerShell 执行，首次运行可能被安全软件提示，请允许。\r\n" +
                "· 卸载会删除 catdl 协议和部署目录，请确认不再需要后再操作。\r\n\r\n" +
                "【适用系统范围】\r\n" +
                "· Windows 10 / Windows 11（x64、x86）。\r\n" +
                "· 依赖系统自带 .NET Framework 4.0+ 与 Windows PowerShell 5.1（系统内置）。\r\n" +
                "· 需配合逍遥一仙 M3U8 批量下载器（v1.4.8 及以上）使用。\r\n" +
                "· 不支持 Windows XP / Vista 及 macOS、Linux。\r\n\r\n" +
                "【免责声明】\r\n" +
                "· 本工具仅供个人学习与技术研究使用，请遵守相关法律法规及网站版权规定。\r\n" +
                "· 使用者需自行确认所下载内容的合法性与授权，作者不对使用后果承担责任。\r\n" +
                "· 本软件按\"现状\"提供，不附带任何明示或暗示担保；因使用或无法使用本软件造成的任何损失，作者概不负责。";

            Form about = new Form {
                Text = "关于 - 猫抓调用M3U8批量下载器",
                Size = new Size(600, 560),
                StartPosition = FormStartPosition.CenterParent,
                FormBorderStyle = FormBorderStyle.FixedDialog,
                MaximizeBox = false, MinimizeBox = false, ShowInTaskbar = false,
                BackColor = Color.FromArgb(244, 246, 251)
            };
            // 内容区 + 底部边框带（24px，顶部一条细线，避免文字贴底）
            TableLayoutPanel wrap = new TableLayoutPanel { Dock = DockStyle.Fill, RowCount = 2, ColumnCount = 1, Margin = Padding.Empty };
            wrap.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            wrap.RowStyles.Add(new RowStyle(SizeType.Absolute, 24));
            TextBox tb = new TextBox {
                Dock = DockStyle.Fill, Multiline = true, ReadOnly = true,
                ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.None,
                Font = new Font("Microsoft YaHei", 10),
                BackColor = Color.FromArgb(244, 246, 251), ForeColor = Color.FromArgb(45, 55, 72),
                Text = info, Padding = new Padding(16, 16, 16, 16), Margin = Padding.Empty
            };
            Panel bottomBand = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(236, 240, 247), Margin = Padding.Empty };
            bottomBand.Paint += (s2, e2) => {
                using (Pen pen = new Pen(Color.FromArgb(214, 220, 232)))
                    e2.Graphics.DrawLine(pen, 0, 0, bottomBand.Width, 0);
            };
            wrap.Controls.Add(tb, 0, 0);
            wrap.Controls.Add(bottomBand, 0, 1);
            about.Controls.Add(wrap);
            // 无确定按钮：用标题栏 X 或 Esc 关闭
            about.KeyPreview = true;
            about.KeyDown += (s2, e2) => { if (e2.KeyCode == Keys.Escape) about.Close(); };
            // TextBox 默认聚焦会全选高亮，激活后清空选择
            about.Activated += (s2, e2) => { tb.SelectionLength = 0; };
            about.ShowDialog(this);
        }

        private void Btn_Click(object sender, EventArgs e)
        {
            if (busy) { MessageBox.Show("当前有操作正在执行，请等待完成。", "请稍候"); return; }
            TileButton b = sender as TileButton;
            OpDef op = b.Tag as OpDef;
            logBox.Clear();
            foreach (var x in buttons) x.Enabled = false;
            statusLabel.Text = "状态：正在执行「" + op.Name + "」…";
            Application.DoEvents();
            Thread t = new Thread(() => RunScript(op));
            t.IsBackground = true;
            t.Start();
        }

        private void RunScript(OpDef op)
        {
            Encoding enc;
            string ps = FindPowerShell(out enc);
            string dir = ScriptsDir();
            string path = Path.Combine(dir, op.Script);
            Log("\n===== 执行 " + op.Name + " =====");
            Log("脚本: " + path);
            int rc = 1;
            try
            {
                if (!File.Exists(path)) { Log("[错误] 脚本不存在: " + path); }
                else
                {
                    ProcessStartInfo psi = new ProcessStartInfo();
                    psi.FileName = ps;
                    // test.ps1 加 -PanelMode：面板内调用保持静默（脚本已无弹窗，参数仅为兼容保留）
                    string extra = (op.Script == "test.ps1") ? " -PanelMode" : "";
                    psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + path + "\"" + extra;
                    psi.RedirectStandardOutput = true;
                    psi.RedirectStandardError = true;
                    psi.UseShellExecute = false;
                    psi.CreateNoWindow = true;
                    psi.StandardOutputEncoding = enc;
                    psi.StandardErrorEncoding = enc;
                    using (Process p = new Process())
                    {
                        p.StartInfo = psi;
                        p.OutputDataReceived += (s, e) => { if (e.Data != null) Log(e.Data); };
                        p.ErrorDataReceived += (s, e) => { if (e.Data != null) Log(e.Data); };
                        p.Start();
                        p.BeginOutputReadLine();
                        p.BeginErrorReadLine();
                        p.WaitForExit();
                        rc = p.ExitCode;
                    }
                }
            }
            catch (Exception ex) { Log("[异常] " + ex.Message); rc = 1; }
            bool ok = (rc == 0);
            statusLabel.BeginInvoke(new Action(() => statusLabel.Text = "状态：" + op.Name + (ok ? "成功 ✔" : "失败（退出码 " + rc + "）✘")));
            Log("\n========== " + op.Name + (ok ? "成功" : "失败（退出码 " + rc + "）") + " ==========");
            BeginInvoke(new Action(() => { foreach (var x in buttons) x.Enabled = true; }));
        }

        private void Log(string line)
        {
            if (logBox.InvokeRequired) { logBox.BeginInvoke(new Action<string>(Log), line); return; }
            logBox.AppendText(line + "\r\n");
            logBox.SelectionStart = logBox.Text.Length;
            logBox.ScrollToCaret();
        }

        // 优先系统 PowerShell 5.1（稳定，避免 pwsh7 CLR 崩溃）；GBK 编码
        private static string FindPowerShell(out Encoding enc)
        {
            string sys51 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                "System32\\WindowsPowerShell\\v1.0\\powershell.exe");
            if (File.Exists(sys51)) { enc = Encoding.GetEncoding(936); return sys51; }
            string pwsh = @"C:\Program Files\PowerShell\7\pwsh.exe";
            if (File.Exists(pwsh)) { enc = new UTF8Encoding(false); return pwsh; }
            enc = Encoding.GetEncoding(936);
            return "powershell.exe";
        }

        // 内嵌脚本资源 -> 文件名映射（编译时用 /resource 嵌入，逻辑名不含点号更安全）
        private static readonly string[] RES_KEYS = { "res_deploy", "res_test", "res_upgrade", "res_uninstall", "res_launcher", "res_icon" };
        private static readonly string[] RES_FILES = { "deploy.ps1", "test.ps1", "upgrade.ps1", "uninstall.ps1", "catcatch_launcher.exe", "catcatch.ico" };

        // 脚本目录：一律用 exe 内嵌脚本释放到 %TEMP%，完全不依赖外部文件/注册表。
        // 每次启动都按资源覆盖释放，保证脚本始终是 exe 自带的权威版本。
        private static string ScriptsDir()
        {
            string dir = Path.Combine(Path.GetTempPath(), "catcatch_panel", "scripts");
            try
            {
                if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
                Assembly asm = Assembly.GetExecutingAssembly();
                for (int i = 0; i < RES_KEYS.Length; i++)
                {
                    string target = Path.Combine(dir, RES_FILES[i]);
                    try
                    {
                        // 资源名可能带命名空间前缀，逐个尝试精确名与 ends-with 匹配
                        Stream s = asm.GetManifestResourceStream(RES_KEYS[i]);
                        if (s == null)
                        {
                            foreach (string rn in asm.GetManifestResourceNames())
                                if (rn.EndsWith("." + RES_KEYS[i], StringComparison.OrdinalIgnoreCase) || rn == RES_KEYS[i])
                                { s = asm.GetManifestResourceStream(rn); break; }
                        }
                        using (s)
                        {
                            if (s == null) continue;
                            byte[] data = new byte[s.Length];
                            s.Read(data, 0, data.Length);
                            // 内容不同才重写，避免无谓写入
                            bool needWrite = !File.Exists(target);
                            if (!needWrite)
                            {
                                byte[] old = File.ReadAllBytes(target);
                                needWrite = old.Length != data.Length;
                                if (!needWrite)
                                    for (int j = 0; j < data.Length; j++)
                                        if (old[j] != data[j]) { needWrite = true; break; }
                            }
                            if (needWrite) File.WriteAllBytes(target, data);
                        }
                    }
                    catch { }
                }
                return dir;
            }
            catch
            {
                // 极端情况下回退到 exe 同级 scripts（兼容旧版）
                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string ext = Path.Combine(baseDir, "scripts");
                return File.Exists(Path.Combine(ext, "test.ps1")) ? ext : baseDir;
            }
        }
    }
}

