using System;
using System.Diagnostics;
using System.Text;

namespace CatcatchLauncher
{
    // 无窗口启动器：由 catdl 协议(URLProtocol.exe)调用。
    // 用法: catcatch_launcher.exe "<桥接脚本路径>" [传给脚本的参数...]
    // 用 CreateNoWindow 启动 PowerShell 执行桥接脚本，彻底杜绝控制台弹窗。
    static class Program
    {
        [STAThread]
        static int Main(string[] args)
        {
            if (args.Length < 1) return 1;
            string script = args[0];
            string ps = System.IO.Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                @"System32\WindowsPowerShell\v1.0\powershell.exe");
            if (!System.IO.File.Exists(ps)) ps = "powershell.exe";

            StringBuilder sb = new StringBuilder();
            sb.Append("-NoProfile -ExecutionPolicy Bypass -File \"");
            sb.Append(script.Replace("\"", "\"\""));
            sb.Append("\"");
            for (int i = 1; i < args.Length; i++)
            {
                sb.Append(" \"");
                sb.Append(args[i].Replace("\"", "\"\""));
                sb.Append("\"");
            }

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = ps;
            psi.Arguments = sb.ToString();
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;

            try
            {
                using (Process p = Process.Start(psi))
                {
                    p.WaitForExit();
                    return p.ExitCode;
                }
            }
            catch { return 1; }
        }
    }
}
