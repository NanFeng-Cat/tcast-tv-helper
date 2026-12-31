using System;
using System.IO;
using System.Windows.Forms;

namespace TCastGui
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            if (args.Length > 0 && args[0] == "--selftest")
            {
                string report;
                int rc = SelfTest.Run(out report);
                try { File.WriteAllText(Path.Combine(Directory.GetCurrentDirectory(), "selftest_result.txt"), report); } catch { }
                Console.WriteLine(report);
                Environment.Exit(rc);
                return;
            }

            string shotPath = null;
            bool light = false;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--demo-shot" && i + 1 < args.Length) shotPath = args[++i];
                if (args[i] == "--light") light = true;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);

            if (shotPath != null)
            {
                FluentTheme.Dark = !light;
                using (var f = new MainForm(true))
                {
                    f.previewPath = shotPath;
                    Application.Run(f);
                }
            }
            else
            {
                using (var f = new MainForm(false))
                    Application.Run(f);
            }
        }
    }
}
